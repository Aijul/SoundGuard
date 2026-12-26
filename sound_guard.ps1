param(
    [switch]$Configure,
    [switch]$Status,
    [switch]$Stop,
    [switch]$DebugLog
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:AppDir      = Join-Path $env:LOCALAPPDATA 'SoundGuard'
$script:ConfigPath  = Join-Path $script:AppDir 'config.json'
$script:LogPath     = Join-Path $script:AppDir 'sound_guard.log'
$script:PidPath     = Join-Path $script:AppDir 'sound_guard.pid'
$script:StartupLink = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs\Startup\SoundGuard.bat'

if (-not (Test-Path -LiteralPath $script:AppDir)) {
    New-Item -ItemType Directory -Path $script:AppDir -Force | Out-Null
}

function Write-GuardLog {
    param([string]$Message)
    $stamp = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss.fff')
    $line = "[$stamp] $Message"
    if ($DebugLog) {
        Write-Host $line
    }
    try {
        if ((Test-Path -LiteralPath $script:LogPath) -and ((Get-Item -LiteralPath $script:LogPath).Length -gt 262144)) {
            $tail = Get-Content -LiteralPath $script:LogPath -Tail 200 -ErrorAction SilentlyContinue
            Set-Content -LiteralPath $script:LogPath -Value $tail -Encoding UTF8 -ErrorAction SilentlyContinue
        }
        Add-Content -LiteralPath $script:LogPath -Value $line -Encoding UTF8 -ErrorAction SilentlyContinue
    } catch {
        # Best-effort logging
    }
}

function Get-RunningGuardProcesses {
    $found = New-Object System.Collections.Generic.List[object]
    $seen = @{}

    if (Test-Path -LiteralPath $script:PidPath) {
        $rawPid = (Get-Content -LiteralPath $script:PidPath -Raw -ErrorAction SilentlyContinue)
        if ($rawPid -and ($rawPid.Trim() -as [int])) {
            $pidNum = [int]$rawPid.Trim()
            if ($pidNum -ne $PID) {
                $proc = Get-Process -Id $pidNum -ErrorAction SilentlyContinue
                if ($proc -and ($proc.ProcessName -match '^powershell|pwsh')) {
                    $seen[$pidNum] = $true
                    $found.Add($proc)
                }
            }
        }
    }

    try {
        $wmiProcs = Get-CimInstance Win32_Process -Filter "Name='powershell.exe' OR Name='pwsh.exe'" -ErrorAction SilentlyContinue
        foreach ($wp in $wmiProcs) {
            if ($wp.ProcessId -eq $PID -or $seen.ContainsKey([int]$wp.ProcessId)) {
                continue
            }
            $cmd = [string]$wp.CommandLine
            if (($cmd -like '*sound_guard.ps1*' -and $cmd -notmatch '-(Stop|Status|Configure)\b') -or ($cmd -like '*SOUNDGUARD_PS__*')) {
                $proc = Get-Process -Id $wp.ProcessId -ErrorAction SilentlyContinue
                if ($proc) {
                    $seen[[int]$wp.ProcessId] = $true
                    $found.Add($proc)
                }
            }
        }
    } catch {
        # Ignore WMI errors
    }

    return $found.ToArray()
}

if ($Stop) {
    $procs = @(Get-RunningGuardProcesses)
    foreach ($p in $procs) {
        try {
            Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
        } catch {
            # Ignore already-exited process
        }
    }
    if (Test-Path -LiteralPath $script:PidPath) {
        Remove-Item -LiteralPath $script:PidPath -Force -ErrorAction SilentlyContinue
    }
    if ($procs.Count -gt 0) {
        Write-GuardLog "Stopped $($procs.Count) Sound Guard process(es)."
    }
    exit 0
}

# Native Windows Core Audio COM interop (zero external modules required; C# 5 compatible for PowerShell 5.1)
$coreAudioCode = @'
using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Threading;

namespace SoundGuardNative
{
    public enum EDataFlow
    {
        eRender = 0,
        eCapture = 1,
        eAll = 2
    }

    public enum ERole
    {
        eConsole = 0,
        eMultimedia = 1,
        eCommunications = 2
    }

    public sealed class AudioEndpointInfo
    {
        public string Id { get; set; }
        public string Name { get; set; }
        public bool IsDefault { get; set; }
        public bool IsDefaultComm { get; set; }
    }

    public sealed class AudioFlowState
    {
        public AudioEndpointInfo[] Endpoints { get; set; }
        public string ConsoleId { get; set; }
        public string MultimediaId { get; set; }
        public string CommId { get; set; }
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct PROPERTYKEY
    {
        public Guid fmtid;
        public uint pid;

        public PROPERTYKEY(Guid fmtid, uint pid)
        {
            this.fmtid = fmtid;
            this.pid = pid;
        }
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct PROPVARIANT
    {
        public ushort vt;
        public ushort wReserved1;
        public ushort wReserved2;
        public ushort wReserved3;
        public IntPtr p1;
        public IntPtr p2;
    }

    [ComImport]
    [Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99")]
    [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IPropertyStore
    {
        [PreserveSig] int GetCount(out uint cProps);
        [PreserveSig] int GetAt(uint iProp, out PROPERTYKEY pkey);
        [PreserveSig] int GetValue(ref PROPERTYKEY key, out PROPVARIANT pv);
        [PreserveSig] int SetValue(ref PROPERTYKEY key, ref PROPVARIANT propvar);
        [PreserveSig] int Commit();
    }

    [ComImport]
    [Guid("D666063F-1587-4E43-81F1-B948E807363F")]
    [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IMMDevice
    {
        [PreserveSig] int Activate(ref Guid iid, uint dwClsCtx, IntPtr pActivationParams, [MarshalAs(UnmanagedType.IUnknown)] out object ppInterface);
        [PreserveSig] int OpenPropertyStore(uint stgmAccess, out IPropertyStore ppProperties);
        [PreserveSig] int GetId([MarshalAs(UnmanagedType.LPWStr)] out string ppstrId);
        [PreserveSig] int GetState(out uint pdwState);
    }

    [ComImport]
    [Guid("0BD7A1BE-7A1A-44DB-8397-CC5392387B5E")]
    [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IMMDeviceCollection
    {
        [PreserveSig] int GetCount(out uint pcDevices);
        [PreserveSig] int Item(uint nDevice, out IMMDevice ppDevice);
    }

    [ComImport]
    [Guid("7991EEC9-7E89-4D85-8390-6C703CEC60C0")]
    [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    public interface IMMNotificationClient
    {
        [PreserveSig] int OnDeviceStateChanged([MarshalAs(UnmanagedType.LPWStr)] string pwstrDeviceId, uint dwNewState);
        [PreserveSig] int OnDeviceAdded([MarshalAs(UnmanagedType.LPWStr)] string pwstrDeviceId);
        [PreserveSig] int OnDeviceRemoved([MarshalAs(UnmanagedType.LPWStr)] string pwstrDeviceId);
        [PreserveSig] int OnDefaultDeviceChanged(EDataFlow flow, ERole role, [MarshalAs(UnmanagedType.LPWStr)] string pwstrDefaultDeviceId);
        [PreserveSig] int OnPropertyValueChanged([MarshalAs(UnmanagedType.LPWStr)] string pwstrDeviceId, PROPERTYKEY key);
    }

    [ComImport]
    [Guid("A95664D2-9614-4F35-A746-DE8DB63617E6")]
    [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IMMDeviceEnumerator
    {
        [PreserveSig] int EnumAudioEndpoints(EDataFlow dataFlow, uint dwStateMask, out IMMDeviceCollection ppDevices);
        [PreserveSig] int GetDefaultAudioEndpoint(EDataFlow dataFlow, ERole role, out IMMDevice ppEndpoint);
        [PreserveSig] int GetDevice([MarshalAs(UnmanagedType.LPWStr)] string pwstrId, out IMMDevice ppDevice);
        [PreserveSig] int RegisterEndpointNotificationCallback(IMMNotificationClient pClient);
        [PreserveSig] int UnregisterEndpointNotificationCallback(IMMNotificationClient pClient);
    }

    [ComImport]
    [Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")]
    internal class MMDeviceEnumeratorComObject
    {
    }

    [ComImport]
    [Guid("F8679F50-850A-41CF-9C72-430F290290C8")]
    [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IPolicyConfig
    {
        [PreserveSig] int GetMixFormat([MarshalAs(UnmanagedType.LPWStr)] string pszDeviceName, IntPtr ppFormat);
        [PreserveSig] int GetDeviceFormat([MarshalAs(UnmanagedType.LPWStr)] string pszDeviceName, int bDefault, IntPtr ppFormat);
        [PreserveSig] int ResetDeviceFormat([MarshalAs(UnmanagedType.LPWStr)] string pszDeviceName);
        [PreserveSig] int SetDeviceFormat([MarshalAs(UnmanagedType.LPWStr)] string pszDeviceName, IntPtr pEndpointFormat, IntPtr mixFormat);
        [PreserveSig] int GetProcessingPeriod([MarshalAs(UnmanagedType.LPWStr)] string pszDeviceName, int bDefault, IntPtr pmftDefaultPeriod, IntPtr pmftMinimumPeriod);
        [PreserveSig] int SetProcessingPeriod([MarshalAs(UnmanagedType.LPWStr)] string pszDeviceName, IntPtr pmftPeriod);
        [PreserveSig] int GetShareMode([MarshalAs(UnmanagedType.LPWStr)] string pszDeviceName, IntPtr pMode);
        [PreserveSig] int SetShareMode([MarshalAs(UnmanagedType.LPWStr)] string pszDeviceName, IntPtr pMode);
        [PreserveSig] int GetPropertyValue([MarshalAs(UnmanagedType.LPWStr)] string pszDeviceName, int bFxStore, IntPtr key, IntPtr pv);
        [PreserveSig] int SetPropertyValue([MarshalAs(UnmanagedType.LPWStr)] string pszDeviceName, int bFxStore, IntPtr key, IntPtr pv);
        [PreserveSig] int SetDefaultEndpoint([MarshalAs(UnmanagedType.LPWStr)] string pszDeviceName, ERole role);
        [PreserveSig] int SetEndpointVisibility([MarshalAs(UnmanagedType.LPWStr)] string pszDeviceName, int bVisible);
    }

    [ComImport]
    [Guid("870AF99C-171D-4F9E-AF0D-E63DF40C2BC9")]
    internal class CPolicyConfigClient
    {
    }

    [ComVisible(true)]
    [ClassInterface(ClassInterfaceType.None)]
    public sealed class AudioEventListener : IMMNotificationClient
    {
        private const uint DEVICE_STATE_ACTIVE = 0x00000001;

        public readonly AutoResetEvent WakeEvent = new AutoResetEvent(false);
        public readonly ConcurrentDictionary<string, DateTime> RecentArrivals =
            new ConcurrentDictionary<string, DateTime>(StringComparer.OrdinalIgnoreCase);

        public int OnDeviceStateChanged(string pwstrDeviceId, uint dwNewState)
        {
            if (!string.IsNullOrEmpty(pwstrDeviceId))
            {
                if (dwNewState == DEVICE_STATE_ACTIVE)
                {
                    RecentArrivals[pwstrDeviceId] = DateTime.UtcNow;
                }
                else
                {
                    DateTime ignored;
                    RecentArrivals.TryRemove(pwstrDeviceId, out ignored);
                }
            }
            WakeEvent.Set();
            return 0;
        }

        public int OnDeviceAdded(string pwstrDeviceId)
        {
            if (!string.IsNullOrEmpty(pwstrDeviceId))
            {
                RecentArrivals[pwstrDeviceId] = DateTime.UtcNow;
            }
            WakeEvent.Set();
            return 0;
        }

        public int OnDeviceRemoved(string pwstrDeviceId)
        {
            if (!string.IsNullOrEmpty(pwstrDeviceId))
            {
                DateTime ignored;
                RecentArrivals.TryRemove(pwstrDeviceId, out ignored);
            }
            WakeEvent.Set();
            return 0;
        }

        public int OnDefaultDeviceChanged(EDataFlow flow, ERole role, string pwstrDefaultDeviceId)
        {
            WakeEvent.Set();
            return 0;
        }

        public int OnPropertyValueChanged(string pwstrDeviceId, PROPERTYKEY key)
        {
            return 0;
        }
    }

    public sealed class CoreAudioManager : IDisposable
    {
        private const uint DEVICE_STATE_ACTIVE = 0x00000001;
        private const uint STGM_READ = 0x00000000;
        private const ushort VT_LPWSTR = 31;

        private static readonly PROPERTYKEY PKEY_Device_FriendlyName =
            new PROPERTYKEY(new Guid("a45c254e-df1c-4efd-8020-67d146a850e0"), 14);

        [DllImport("ole32.dll")]
        private static extern int PropVariantClear(ref PROPVARIANT pvar);

        private IMMDeviceEnumerator _enumerator;
        private AudioEventListener _listener;
        private bool _disposed;

        public CoreAudioManager(bool listenForEvents)
        {
            _enumerator = (IMMDeviceEnumerator)new MMDeviceEnumeratorComObject();
            if (listenForEvents)
            {
                _listener = new AudioEventListener();
                int hr = _enumerator.RegisterEndpointNotificationCallback(_listener);
                if (hr != 0)
                {
                    Marshal.ThrowExceptionForHR(hr);
                }
            }
        }

        public bool WaitForChange(int timeoutMs)
        {
            if (_listener == null)
            {
                Thread.Sleep(timeoutMs);
                return false;
            }
            return _listener.WakeEvent.WaitOne(timeoutMs);
        }

        public double SecondsSinceArrival(string deviceId)
        {
            if (_listener != null && !string.IsNullOrEmpty(deviceId))
            {
                DateTime arrivedUtc;
                if (_listener.RecentArrivals.TryGetValue(deviceId, out arrivedUtc))
                {
                    return (DateTime.UtcNow - arrivedUtc).TotalSeconds;
                }
            }
            return -1.0;
        }

        public void ClearRecentArrival(string deviceId)
        {
            if (_listener != null && !string.IsNullOrEmpty(deviceId))
            {
                DateTime ignored;
                _listener.RecentArrivals.TryRemove(deviceId, out ignored);
            }
        }

        private string GetDefaultId(EDataFlow flow, ERole role)
        {
            IMMDevice dev = null;
            try
            {
                int hr = _enumerator.GetDefaultAudioEndpoint(flow, role, out dev);
                if (hr != 0 || dev == null)
                {
                    return null;
                }
                string id;
                if (dev.GetId(out id) == 0)
                {
                    return id;
                }
                return null;
            }
            finally
            {
                if (dev != null)
                {
                    Marshal.ReleaseComObject(dev);
                }
            }
        }

        private static string GetFriendlyName(IMMDevice device)
        {
            IPropertyStore store = null;
            PROPVARIANT pv = new PROPVARIANT();
            try
            {
                if (device.OpenPropertyStore(STGM_READ, out store) != 0 || store == null)
                {
                    return "(Unknown Device)";
                }
                PROPERTYKEY key = PKEY_Device_FriendlyName;
                if (store.GetValue(ref key, out pv) == 0 && pv.vt == VT_LPWSTR && pv.p1 != IntPtr.Zero)
                {
                    string val = Marshal.PtrToStringUni(pv.p1);
                    if (!string.IsNullOrEmpty(val))
                    {
                        return val;
                    }
                }
                return "(Unknown Device)";
            }
            finally
            {
                PropVariantClear(ref pv);
                if (store != null)
                {
                    Marshal.ReleaseComObject(store);
                }
            }
        }

        public AudioFlowState GetFlowState(EDataFlow flow)
        {
            string consoleId = GetDefaultId(flow, ERole.eConsole);
            string multimediaId = GetDefaultId(flow, ERole.eMultimedia);
            string commId = GetDefaultId(flow, ERole.eCommunications);

            List<AudioEndpointInfo> list = new List<AudioEndpointInfo>();
            IMMDeviceCollection collection = null;
            try
            {
                int hr = _enumerator.EnumAudioEndpoints(flow, DEVICE_STATE_ACTIVE, out collection);
                if (hr == 0 && collection != null)
                {
                    uint count;
                    if (collection.GetCount(out count) == 0)
                    {
                        for (uint i = 0; i < count; i++)
                        {
                            IMMDevice dev = null;
                            try
                            {
                                if (collection.Item(i, out dev) == 0 && dev != null)
                                {
                                    string id;
                                    if (dev.GetId(out id) == 0 && !string.IsNullOrEmpty(id))
                                    {
                                        AudioEndpointInfo info = new AudioEndpointInfo();
                                        info.Id = id;
                                        info.Name = GetFriendlyName(dev);
                                        info.IsDefault = string.Equals(id, consoleId, StringComparison.OrdinalIgnoreCase);
                                        info.IsDefaultComm = string.Equals(id, commId, StringComparison.OrdinalIgnoreCase);
                                        list.Add(info);
                                    }
                                }
                            }
                            finally
                            {
                                if (dev != null)
                                {
                                    Marshal.ReleaseComObject(dev);
                                }
                            }
                        }
                    }
                }
            }
            finally
            {
                if (collection != null)
                {
                    Marshal.ReleaseComObject(collection);
                }
            }

            AudioFlowState state = new AudioFlowState();
            state.Endpoints = list.ToArray();
            state.ConsoleId = consoleId;
            state.MultimediaId = multimediaId;
            state.CommId = commId;
            return state;
        }

        public static int SetDefaultEndpoint(string deviceId, bool setDefault, bool setComm)
        {
            IPolicyConfig policy = null;
            try
            {
                policy = (IPolicyConfig)new CPolicyConfigClient();
                int hr = 0;
                if (setDefault)
                {
                    hr = policy.SetDefaultEndpoint(deviceId, ERole.eConsole);
                    if (hr != 0) return hr;
                    hr = policy.SetDefaultEndpoint(deviceId, ERole.eMultimedia);
                    if (hr != 0) return hr;
                }
                if (setComm)
                {
                    hr = policy.SetDefaultEndpoint(deviceId, ERole.eCommunications);
                    if (hr != 0) return hr;
                }
                return 0;
            }
            finally
            {
                if (policy != null)
                {
                    Marshal.ReleaseComObject(policy);
                }
            }
        }

        public void Dispose()
        {
            if (_disposed) return;
            _disposed = true;
            try
            {
                if (_enumerator != null && _listener != null)
                {
                    _enumerator.UnregisterEndpointNotificationCallback(_listener);
                }
            }
            catch
            {
            }
            if (_listener != null)
            {
                _listener.WakeEvent.Dispose();
                _listener = null;
            }
            if (_enumerator != null)
            {
                Marshal.ReleaseComObject(_enumerator);
                _enumerator = null;
            }
        }
    }
}
'@

if (-not ('SoundGuardNative.CoreAudioManager' -as [type])) {
    Add-Type -TypeDefinition $coreAudioCode -Language CSharp
}

function Get-DefaultConfig {
    return [ordered]@{
        output = [ordered]@{
            mode       = 'auto'
            deviceId   = ''
            deviceName = ''
        }
        input = [ordered]@{
            mode       = 'auto'
            deviceId   = ''
            deviceName = ''
        }
        arrivalGraceSeconds = 15
    }
}

function Load-GuardConfig {
    $cfg = Get-DefaultConfig
    if (-not (Test-Path -LiteralPath $script:ConfigPath)) {
        return $cfg
    }
    try {
        $raw = Get-Content -LiteralPath $script:ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($flowKey in @('output', 'input')) {
            $flowProp = $raw.PSObject.Properties[$flowKey]
            if ($null -ne $flowProp -and $null -ne $flowProp.Value) {
                $flowObj = $flowProp.Value
                $mProp = $flowObj.PSObject.Properties['mode']
                if ($null -ne $mProp -and ([string]$mProp.Value) -in @('lock', 'auto', 'off')) {
                    $cfg[$flowKey].mode = [string]$mProp.Value
                }
                $idProp = $flowObj.PSObject.Properties['deviceId']
                if ($null -ne $idProp -and $null -ne $idProp.Value) {
                    $cfg[$flowKey].deviceId = [string]$idProp.Value
                }
                $nameProp = $flowObj.PSObject.Properties['deviceName']
                if ($null -ne $nameProp -and $null -ne $nameProp.Value) {
                    $cfg[$flowKey].deviceName = [string]$nameProp.Value
                }
            }
        }
        $graceProp = $raw.PSObject.Properties['arrivalGraceSeconds']
        if ($null -ne $graceProp -and $null -ne $graceProp.Value -and ($graceProp.Value -as [int])) {
            $cfg.arrivalGraceSeconds = [Math]::Max(3, [int]$graceProp.Value)
        }
    } catch {
        Write-GuardLog "Warning: failed to read config.json, using defaults. Error: $($_.Exception.Message)"
    }
    return $cfg
}

function Save-GuardConfig {
    param($Config)
    $json = $Config | ConvertTo-Json -Depth 5
    Set-Content -LiteralPath $script:ConfigPath -Value $json -Encoding UTF8
}

function Find-ConfiguredEndpoint {
    param(
        [SoundGuardNative.AudioEndpointInfo[]]$Endpoints,
        $FlowConfig
    )
    if ($null -eq $Endpoints -or $Endpoints.Count -eq 0) {
        return $null
    }
    $cfgId = [string]$FlowConfig.deviceId
    $cfgName = [string]$FlowConfig.deviceName

    if (-not [string]::IsNullOrWhiteSpace($cfgId)) {
        foreach ($ep in $Endpoints) {
            if ([string]::Equals($ep.Id, $cfgId, [StringComparison]::OrdinalIgnoreCase)) {
                return $ep
            }
        }
    }
    if (-not [string]::IsNullOrWhiteSpace($cfgName)) {
        foreach ($ep in $Endpoints) {
            if ([string]::Equals($ep.Name, $cfgName, [StringComparison]::OrdinalIgnoreCase)) {
                return $ep
            }
        }
        foreach ($ep in $Endpoints) {
            if ($ep.Name -like "*$cfgName*") {
                return $ep
            }
        }
    }
    return $null
}

function Prompt-FlowSelection {
    param(
        [SoundGuardNative.CoreAudioManager]$Audio,
        [SoundGuardNative.EDataFlow]$Flow,
        [string]$Title,
        [string]$Label,
        $CurrentFlowConfig
    )

    $state = $Audio.GetFlowState($Flow)
    $endpoints = @($state.Endpoints)

    Write-Host ''
    Write-Host "--- $Title ---" -ForegroundColor Cyan
    Write-Host '  [0] Auto-guard (block newly plugged USB devices, allow manual switches)'

    $defaultChoice = '0'
    for ($i = 0; $i -lt $endpoints.Count; $i++) {
        $num = $i + 1
        $ep = $endpoints[$i]
        $tags = New-Object System.Collections.Generic.List[string]
        if ($ep.IsDefault) {
            $tags.Add('CURRENT DEFAULT')
            if ($defaultChoice -eq '0') {
                $defaultChoice = [string]$num
            }
        }
        if ($CurrentFlowConfig.mode -eq 'lock' -and (
            ([string]::Equals($ep.Id, $CurrentFlowConfig.deviceId, [StringComparison]::OrdinalIgnoreCase)) -or
            (-not [string]::IsNullOrWhiteSpace($CurrentFlowConfig.deviceName) -and [string]::Equals($ep.Name, $CurrentFlowConfig.deviceName, [StringComparison]::OrdinalIgnoreCase))
        )) {
            $tags.Add('SAVED')
            $defaultChoice = [string]$num
        }
        $tagText = ''
        if ($tags.Count -gt 0) {
            $tagText = '  [' + ($tags -join ', ') + ']'
        }
        Write-Host ("  [{0}] {1}{2}" -f $num, $ep.Name, $tagText)
    }

    if ($endpoints.Count -eq 0) {
        Write-Host '  (No active devices detected right now)' -ForegroundColor Yellow
    }
    Write-Host "  [S] Skip (do not guard $Label)"

    while ($true) {
        $answer = Read-Host "Select your main $Label [Enter for $defaultChoice]"
        if ([string]::IsNullOrWhiteSpace($answer)) {
            $answer = $defaultChoice
        }
        $answer = $answer.Trim()

        if ($answer -match '^[sS]$') {
            return [ordered]@{ mode = 'off'; deviceId = ''; deviceName = '' }
        }
        if ($answer -eq '0') {
            return [ordered]@{ mode = 'auto'; deviceId = ''; deviceName = '' }
        }
        $idx = 0
        if ([int]::TryParse($answer, [ref]$idx) -and $idx -ge 1 -and $idx -le $endpoints.Count) {
            $chosen = $endpoints[$idx - 1]
            return [ordered]@{
                mode       = 'lock'
                deviceId   = $chosen.Id
                deviceName = $chosen.Name
            }
        }
        Write-Host "Invalid choice '$answer'. Enter 0-$($endpoints.Count), S, or press Enter." -ForegroundColor Yellow
    }
}

if ($Configure) {
    $audio = New-Object SoundGuardNative.CoreAudioManager($false)
    try {
        $cfg = Load-GuardConfig

        Write-Host '============================================================' -ForegroundColor Green
        Write-Host '  Sound Guard - Main Output & Input Device Setup' -ForegroundColor Green
        Write-Host '============================================================' -ForegroundColor Green
        Write-Host 'Pick your main Speaker/Headphone and Microphone to lock them'
        Write-Host 'against Windows auto-switching whenever USB devices plug in'
        Write-Host '(DualSense / DS5, webcams, headsets, docks, etc.).'

        $cfg.output = Prompt-FlowSelection -Audio $audio -Flow ([SoundGuardNative.EDataFlow]::eRender) `
            -Title 'OUTPUT Devices (Speakers / Headphones)' -Label 'Output (Speaker/Headphone)' -CurrentFlowConfig $cfg.output

        $cfg.input = Prompt-FlowSelection -Audio $audio -Flow ([SoundGuardNative.EDataFlow]::eCapture) `
            -Title 'INPUT Devices (Microphones)' -Label 'Input (Microphone)' -CurrentFlowConfig $cfg.input

        Save-GuardConfig -Config $cfg

        # Apply locked devices immediately so Windows switches back right away
        if ($cfg.output.mode -eq 'lock' -and -not [string]::IsNullOrWhiteSpace($cfg.output.deviceId)) {
            $hr = [SoundGuardNative.CoreAudioManager]::SetDefaultEndpoint($cfg.output.deviceId, $true, $true)
            if ($hr -eq 0) {
                Write-Host "Set default Output now -> $($cfg.output.deviceName)" -ForegroundColor Green
            } else {
                Write-Host ("Warning: could not set Output immediately (HRESULT 0x{0:X8})" -f $hr) -ForegroundColor Yellow
            }
        }
        if ($cfg.input.mode -eq 'lock' -and -not [string]::IsNullOrWhiteSpace($cfg.input.deviceId)) {
            $hr = [SoundGuardNative.CoreAudioManager]::SetDefaultEndpoint($cfg.input.deviceId, $true, $true)
            if ($hr -eq 0) {
                Write-Host "Set default Input  now -> $($cfg.input.deviceName)" -ForegroundColor Green
            } else {
                Write-Host ("Warning: could not set Input immediately (HRESULT 0x{0:X8})" -f $hr) -ForegroundColor Yellow
            }
        }

        Write-Host ''
        Write-Host "Saved configuration to: $script:ConfigPath" -ForegroundColor Cyan
        Write-GuardLog "Configuration updated: output=$($cfg.output.mode)('$($cfg.output.deviceName)'), input=$($cfg.input.mode)('$($cfg.input.deviceName)')"
    } finally {
        $audio.Dispose()
    }
    exit 0
}

if ($Status) {
    $procs = @(Get-RunningGuardProcesses)
    $cfg = Load-GuardConfig
    $audio = New-Object SoundGuardNative.CoreAudioManager($false)
    try {
        $outState = $audio.GetFlowState([SoundGuardNative.EDataFlow]::eRender)
        $inState  = $audio.GetFlowState([SoundGuardNative.EDataFlow]::eCapture)

        $curOut = ($outState.Endpoints | Where-Object { $_.IsDefault } | Select-Object -First 1)
        $curIn  = ($inState.Endpoints  | Where-Object { $_.IsDefault } | Select-Object -First 1)

        Write-Host '=== Sound Guard Status ===' -ForegroundColor Cyan
        if ($procs.Count -gt 0) {
            $pids = ($procs | ForEach-Object { $_.Id }) -join ', '
            Write-Host "Process:  RUNNING (PID: $pids)" -ForegroundColor Green
        } else {
            Write-Host 'Process:  NOT RUNNING' -ForegroundColor Red
        }
        Write-Host ("Startup:  {0}" -f ($(if (Test-Path -LiteralPath $script:StartupLink) { 'INSTALLED' } else { 'NOT INSTALLED' })))
        Write-Host "Config:   $script:ConfigPath"
        Write-Host "Log:      $script:LogPath"
        Write-Host ''
        Write-Host ("Output rule:    {0} {1}" -f $cfg.output.mode.ToUpper(), ($(if ($cfg.output.mode -eq 'lock') { "-> $($cfg.output.deviceName)" } else { '' })))
        Write-Host ("Current Output: {0}" -f ($(if ($curOut) { $curOut.Name } else { '(none)' })))
        Write-Host ("Input rule:     {0} {1}" -f $cfg.input.mode.ToUpper(), ($(if ($cfg.input.mode -eq 'lock') { "-> $($cfg.input.deviceName)" } else { '' })))
        Write-Host ("Current Input:  {0}" -f ($(if ($curIn) { $curIn.Name } else { '(none)' })))

        if (Test-Path -LiteralPath $script:LogPath) {
            Write-Host ''
            Write-Host '--- Recent Log ---' -ForegroundColor Cyan
            Get-Content -LiteralPath $script:LogPath -Tail 12
        }
    } finally {
        $audio.Dispose()
    }
    exit 0
}

# ==============================================================================
# Background Guard Loop
# ==============================================================================
$createdNew = $false
$mutex = New-Object System.Threading.Mutex($true, 'Local\SoundGuardMutex', [ref]$createdNew)
if (-not $createdNew) {
    if ($DebugLog) {
        Write-Host 'Sound Guard is already running. Stop it first with sound_guard.bat --stop.' -ForegroundColor Yellow
    }
    exit 0
}

$audio = $null
try {
    Set-Content -LiteralPath $script:PidPath -Value ([string]$PID) -Encoding ASCII -Force

    $cfg = Load-GuardConfig
    $graceSeconds = [int]$cfg.arrivalGraceSeconds
    $audio = New-Object SoundGuardNative.CoreAudioManager($true)

    Write-GuardLog "Sound Guard started (PID $PID). Output=$($cfg.output.mode)('$($cfg.output.deviceName)'), Input=$($cfg.input.mode)('$($cfg.input.deviceName)'), Grace=${graceSeconds}s"

    # Per-flow runtime tracker (used by Auto-Guard and as fallback when a locked device is unplugged)
    $trackers = @{
        output = @{
            flow         = [SoundGuardNative.EDataFlow]::eRender
            label        = 'Output'
            knownDevices = @{}
            initialized  = $false
            lockedDefId  = $null
            lockedCommId = $null
        }
        input = @{
            flow         = [SoundGuardNative.EDataFlow]::eCapture
            label        = 'Input'
            knownDevices = @{}
            initialized  = $false
            lockedDefId  = $null
            lockedCommId = $null
        }
    }

    function Enforce-Flow {
        param(
            [string]$FlowKey,
            $FlowConfig,
            $Tracker
        )

        if ($FlowConfig.mode -eq 'off') {
            return
        }

        $now = [DateTime]::UtcNow
        $state = $audio.GetFlowState($Tracker.flow)
        $endpoints = @($state.Endpoints)

        $byId = @{}
        foreach ($ep in $endpoints) {
            $byId[$ep.Id] = $ep
        }

        # Drop disconnected endpoints so re-plugging an old USB device is caught as a fresh arrival
        foreach ($id in @($Tracker.knownDevices.Keys)) {
            if (-not $byId.ContainsKey($id)) {
                $Tracker.knownDevices.Remove($id)
                $audio.ClearRecentArrival($id)
            }
        }

        if ($endpoints.Count -eq 0) {
            return
        }

        if (-not $Tracker.initialized) {
            foreach ($ep in $endpoints) {
                $Tracker.knownDevices[$ep.Id] = [DateTime]::MinValue
            }
            $Tracker.lockedDefId  = $state.ConsoleId
            $Tracker.lockedCommId = $state.CommId
            $Tracker.initialized  = $true
        } else {
            foreach ($ep in $endpoints) {
                if (-not $Tracker.knownDevices.ContainsKey($ep.Id)) {
                    $Tracker.knownDevices[$ep.Id] = $now
                    Write-GuardLog "[$($Tracker.label)] USB/Audio device arrived: $($ep.Name)"
                }
            }
        }

        # Mode 1: Pinned Main Device (strictly enforced whenever connected)
        if ($FlowConfig.mode -eq 'lock') {
            $target = Find-ConfiguredEndpoint -Endpoints $endpoints -FlowConfig $FlowConfig
            if ($null -ne $target) {
                $needDefault = ([string]::IsNullOrEmpty($state.ConsoleId) -or -not [string]::Equals($state.ConsoleId, $target.Id, [StringComparison]::OrdinalIgnoreCase)) -or
                               ([string]::IsNullOrEmpty($state.MultimediaId) -or -not [string]::Equals($state.MultimediaId, $target.Id, [StringComparison]::OrdinalIgnoreCase))
                $needComm    = ([string]::IsNullOrEmpty($state.CommId) -or -not [string]::Equals($state.CommId, $target.Id, [StringComparison]::OrdinalIgnoreCase))

                if ($needDefault -or $needComm) {
                    $hijackerName = if ($state.ConsoleId -and $byId.ContainsKey($state.ConsoleId)) { $byId[$state.ConsoleId].Name } else { 'unknown' }
                    $hr = [SoundGuardNative.CoreAudioManager]::SetDefaultEndpoint($target.Id, $needDefault, $needComm)
                    if ($hr -eq 0) {
                        Write-GuardLog "[$($Tracker.label)] Reverted switch (was '$hijackerName') -> locked '$($target.Name)'"
                    } else {
                        Write-GuardLog ("[$($Tracker.label)] Failed to restore '$($target.Name)' (HRESULT 0x{0:X8})" -f $hr)
                    }
                }

                $Tracker.lockedDefId  = $target.Id
                $Tracker.lockedCommId = $target.Id
                return
            }
        }

        # Mode 2: Smart Auto-Guard (also serves as fallback if pinned device is temporarily unplugged)
        $isRecent = {
            param([string]$DevId)
            if ([string]::IsNullOrEmpty($DevId)) { return $false }

            $secs = $audio.SecondsSinceArrival($DevId)
            if ($secs -ge 0 -and $secs -le $graceSeconds) {
                return $true
            }
            if ($Tracker.knownDevices.ContainsKey($DevId)) {
                $seenAt = $Tracker.knownDevices[$DevId]
                if ($seenAt -ne [DateTime]::MinValue -and (($now - $seenAt).TotalSeconds -le $graceSeconds)) {
                    return $true
                }
            }
            return $false
        }

        $restoreDef = $false
        $curDefId = $state.ConsoleId
        if (-not [string]::IsNullOrEmpty($curDefId)) {
            if ([string]::IsNullOrEmpty($Tracker.lockedDefId) -or -not $byId.ContainsKey($Tracker.lockedDefId)) {
                $Tracker.lockedDefId = $curDefId
            } elseif (-not [string]::Equals($curDefId, $Tracker.lockedDefId, [StringComparison]::OrdinalIgnoreCase)) {
                if (& $isRecent $curDefId) {
                    $restoreDef = $true
                } else {
                    $newName = if ($byId.ContainsKey($curDefId)) { $byId[$curDefId].Name } else { $curDefId }
                    Write-GuardLog "[$($Tracker.label)] Manual switch detected -> adopting '$newName'"
                    $Tracker.lockedDefId = $curDefId
                }
            } elseif (-not [string]::IsNullOrEmpty($state.MultimediaId) -and -not [string]::Equals($state.MultimediaId, $Tracker.lockedDefId, [StringComparison]::OrdinalIgnoreCase)) {
                if (& $isRecent $state.MultimediaId) {
                    $restoreDef = $true
                }
            }
        }

        $restoreComm = $false
        $curCommId = $state.CommId
        if (-not [string]::IsNullOrEmpty($curCommId)) {
            if ([string]::IsNullOrEmpty($Tracker.lockedCommId) -or -not $byId.ContainsKey($Tracker.lockedCommId)) {
                $Tracker.lockedCommId = $curCommId
            } elseif (-not [string]::Equals($curCommId, $Tracker.lockedCommId, [StringComparison]::OrdinalIgnoreCase)) {
                if (& $isRecent $curCommId) {
                    $restoreComm = $true
                } else {
                    $Tracker.lockedCommId = $curCommId
                }
            }
        }

        if ($restoreDef -and $restoreComm -and [string]::Equals($Tracker.lockedDefId, $Tracker.lockedCommId, [StringComparison]::OrdinalIgnoreCase)) {
            $hr = [SoundGuardNative.CoreAudioManager]::SetDefaultEndpoint($Tracker.lockedDefId, $true, $true)
            $restoredName = if ($byId.ContainsKey($Tracker.lockedDefId)) { $byId[$Tracker.lockedDefId].Name } else { $Tracker.lockedDefId }
            if ($hr -eq 0) {
                Write-GuardLog "[$($Tracker.label)] Blocked USB auto-switch -> restored '$restoredName'"
            } else {
                Write-GuardLog ("[$($Tracker.label)] Restore failed (HRESULT 0x{0:X8})" -f $hr)
            }
        } else {
            if ($restoreDef) {
                $hr = [SoundGuardNative.CoreAudioManager]::SetDefaultEndpoint($Tracker.lockedDefId, $true, $false)
                $restoredName = if ($byId.ContainsKey($Tracker.lockedDefId)) { $byId[$Tracker.lockedDefId].Name } else { $Tracker.lockedDefId }
                if ($hr -eq 0) {
                    Write-GuardLog "[$($Tracker.label)] Blocked USB auto-switch (Default) -> restored '$restoredName'"
                }
            }
            if ($restoreComm) {
                $hr = [SoundGuardNative.CoreAudioManager]::SetDefaultEndpoint($Tracker.lockedCommId, $false, $true)
                $restoredName = if ($byId.ContainsKey($Tracker.lockedCommId)) { $byId[$Tracker.lockedCommId].Name } else { $Tracker.lockedCommId }
                if ($hr -eq 0) {
                    Write-GuardLog "[$($Tracker.label)] Blocked USB auto-switch (Communications) -> restored '$restoredName'"
                }
            }
        }
    }

    # Initial check right at startup
    Enforce-Flow -FlowKey 'output' -FlowConfig $cfg.output -Tracker $trackers.output
    Enforce-Flow -FlowKey 'input'  -FlowConfig $cfg.input  -Tracker $trackers.input

    while ($true) {
        # Wakes up in <1ms on any Windows Core Audio notification; 500ms safety fallback
        $null = $audio.WaitForChange(500)
        try {
            Enforce-Flow -FlowKey 'output' -FlowConfig $cfg.output -Tracker $trackers.output
            Enforce-Flow -FlowKey 'input'  -FlowConfig $cfg.input  -Tracker $trackers.input
        } catch {
            Write-GuardLog "Transient loop error: $($_.Exception.Message)"
        }
    }
} catch {
    Write-GuardLog "FATAL: $($_.Exception.Message)"
    if ($DebugLog) {
        Write-Host "FATAL: $($_.Exception.Message)" -ForegroundColor Red
    }
    exit 1
} finally {
    if ($null -ne $audio) {
        $audio.Dispose()
    }
    if (Test-Path -LiteralPath $script:PidPath) {
        Remove-Item -LiteralPath $script:PidPath -Force -ErrorAction SilentlyContinue
    }
    $mutex.ReleaseMutex()
    $mutex.Dispose()
}
