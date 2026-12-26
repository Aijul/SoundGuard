<#
.SYNOPSIS
    Sound Guard - Stops Windows from automatically hijacking your default audio
    devices whenever a USB audio device is plugged in.

.DESCRIPTION
    Uses Windows Core Audio COM interfaces (IMMDeviceEnumerator,
    IMMNotificationClient, IPolicyConfig) directly via inline C# with zero
    third-party dependencies and zero internet access.

    Reacts instantaneously to Windows audio endpoint notifications with near-zero
    idle CPU usage, writes rotating logs to %LOCALAPPDATA%\SoundGuard\, and
    optionally displays a system tray icon with quick pause/resume controls.

.EXAMPLE
    .\SoundGuard.ps1
    Starts Sound Guard in the background with a system tray icon.

.EXAMPLE
    .\SoundGuard.ps1 -Status
    Shows whether Sound Guard is running and which devices are locked.

.EXAMPLE
    .\SoundGuard.ps1 -List
    Lists all active Windows recording and playback audio devices.
#>
[CmdletBinding()]
param(
    [switch]$Status,
    [switch]$List,
    [switch]$Stop,
    [switch]$Pause,
    [int]$PauseMinutes = 0,
    [switch]$Resume,
    [switch]$NoTray,
    [switch]$InstallTask,
    [switch]$UninstallTask,
    [switch]$QuickInstall,
    [switch]$SetupInstall,
    [switch]$Version,
    [string]$PreferredMic,
    [string]$PreferredSpeaker,
    [int]$ArrivalGraceSeconds = -1,
    [string]$ConfigPath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:AppVersion = '0.4.5'
$script:TaskName = 'SoundGuard'
$script:MutexName = 'Local\SoundGuardMutex'
$script:StopEventName = 'Local\SoundGuardStopEvent'
$script:PauseEventName = 'Local\SoundGuardPauseEvent'
$script:ResumeEventName = 'Local\SoundGuardResumeEvent'
$script:AppDataDir = Join-Path -Path $env:LOCALAPPDATA -ChildPath 'SoundGuard'
$script:DefaultConfigPath = Join-Path -Path $script:AppDataDir -ChildPath 'config.json'
$script:StatePath = Join-Path -Path $script:AppDataDir -ChildPath 'state.json'
$script:LogPath = Join-Path -Path $script:AppDataDir -ChildPath 'soundguard.log'

if ([string]::IsNullOrWhiteSpace($ConfigPath)) {
    $ConfigPath = $script:DefaultConfigPath
}

function Initialize-AppDirectory {
    [CmdletBinding()]
    param()
    if (-not (Test-Path -LiteralPath $script:AppDataDir)) {
        New-Item -ItemType Directory -Path $script:AppDataDir -Force | Out-Null
    }
}

function Get-DefaultConfig {
    [CmdletBinding()]
    param()
    return [ordered]@{
        guardCapture        = $true
        guardPlayback       = $true
        preferredMic        = ''
        preferredSpeaker    = ''
        arrivalGraceSeconds = 15
        showTrayIcon        = $true
    }
}

function Read-SoundGuardConfig {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path
    )

    $cfg = Get-DefaultConfig
    if (Test-Path -LiteralPath $Path) {
        try {
            $raw = Get-Content -LiteralPath $Path -Raw -Encoding UTF8
            if (-not [string]::IsNullOrWhiteSpace($raw)) {
                $parsed = $raw | ConvertFrom-Json
                if ($null -ne $parsed.PSObject.Properties['guardCapture']) {
                    $cfg.guardCapture = [bool]$parsed.guardCapture
                }
                if ($null -ne $parsed.PSObject.Properties['guardPlayback']) {
                    $cfg.guardPlayback = [bool]$parsed.guardPlayback
                }
                if ($null -ne $parsed.PSObject.Properties['preferredMic']) {
                    $cfg.preferredMic = [string]$parsed.preferredMic
                }
                if ($null -ne $parsed.PSObject.Properties['preferredSpeaker']) {
                    $cfg.preferredSpeaker = [string]$parsed.preferredSpeaker
                }
                if ($null -ne $parsed.PSObject.Properties['arrivalGraceSeconds']) {
                    $cfg.arrivalGraceSeconds = [Math]::Max(3, [int]$parsed.arrivalGraceSeconds)
                }
                if ($null -ne $parsed.PSObject.Properties['showTrayIcon']) {
                    $cfg.showTrayIcon = [bool]$parsed.showTrayIcon
                }
            }
        } catch {
            Write-Warning ("Could not parse config file '{0}': {1}. Using defaults." -f $Path, $_.Exception.Message)
        }
    } else {
        Initialize-AppDirectory
        Save-SoundGuardConfig -Path $Path -Config $cfg
    }

    return $cfg
}

function Save-SoundGuardConfig {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path,
        [Parameter(Mandatory = $true)]
        [System.Collections.IDictionary]$Config
    )

    $parent = Split-Path -Path $Path -Parent
    if (-not [string]::IsNullOrWhiteSpace($parent) -and -not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
    $json = $Config | ConvertTo-Json -Depth 4
    Set-Content -LiteralPath $Path -Value $json -Encoding UTF8
}

function Add-CoreAudioType {
    [CmdletBinding()]
    param()

    if ('SoundGuard.CoreAudio.AudioGuardEngine' -as [type]) {
        return
    }

    $csharpSource = @'
using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

namespace SoundGuard.CoreAudio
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

    [Flags]
    public enum DeviceState : uint
    {
        Active = 0x00000001,
        Disabled = 0x00000002,
        NotPresent = 0x00000004,
        Unplugged = 0x00000008,
        All = 0x0000000F
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct PROPERTYKEY
    {
        public Guid fmtid;
        public uint pid;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct PROPVARIANT
    {
        public ushort vt;
        public ushort wReserved1;
        public ushort wReserved2;
        public ushort wReserved3;
        public IntPtr ptr;
        public IntPtr ptr2;
    }

    [ComImport]
    [Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")]
    internal class MMDeviceEnumeratorComObject
    {
    }

    [ComImport]
    [Guid("870AF99C-171D-4F9E-AF0D-E63DF40C2BC9")]
    internal class PolicyConfigClientComObject
    {
    }

    [ComImport]
    [Guid("A95664D2-9614-4F35-A746-DE8DB63617E6")]
    [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IMMDeviceEnumerator
    {
        [PreserveSig]
        int EnumAudioEndpoints(EDataFlow dataFlow, uint dwStateMask, out IMMDeviceCollection ppDevices);

        [PreserveSig]
        int GetDefaultAudioEndpoint(EDataFlow dataFlow, ERole role, out IMMDevice ppEndpoint);

        [PreserveSig]
        int GetDevice([MarshalAs(UnmanagedType.LPWStr)] string pwstrId, out IMMDevice ppDevice);

        [PreserveSig]
        int RegisterEndpointNotificationCallback(IMMNotificationClient pClient);

        [PreserveSig]
        int UnregisterEndpointNotificationCallback(IMMNotificationClient pClient);
    }

    [ComImport]
    [Guid("0BD7A1BE-7A1A-44DB-8397-CC5392387B5E")]
    [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IMMDeviceCollection
    {
        [PreserveSig]
        int GetCount(out uint pcDevices);

        [PreserveSig]
        int Item(uint nDevice, out IMMDevice ppDevice);
    }

    [ComImport]
    [Guid("D666063F-1587-4E43-81F1-B948E807363F")]
    [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IMMDevice
    {
        [PreserveSig]
        int Activate(ref Guid iid, uint dwClsCtx, IntPtr pActivationParams, out IntPtr ppInterface);

        [PreserveSig]
        int OpenPropertyStore(uint stgmAccess, out IPropertyStore ppProperties);

        [PreserveSig]
        int GetId([MarshalAs(UnmanagedType.LPWStr)] out string ppstrId);

        [PreserveSig]
        int GetState(out uint pdwState);
    }

    [ComImport]
    [Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99")]
    [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IPropertyStore
    {
        [PreserveSig]
        int GetCount(out uint cProps);

        [PreserveSig]
        int GetAt(uint iProp, out PROPERTYKEY pkey);

        [PreserveSig]
        int GetValue(ref PROPERTYKEY key, out PROPVARIANT pv);

        [PreserveSig]
        int SetValue(ref PROPERTYKEY key, ref PROPVARIANT propvar);

        [PreserveSig]
        int Commit();
    }

    [ComImport]
    [Guid("7991EEC9-7E89-4D85-8390-6C703CEC60C0")]
    [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IMMNotificationClient
    {
        [PreserveSig]
        int OnDeviceStateChanged([MarshalAs(UnmanagedType.LPWStr)] string pwstrDeviceId, uint dwNewState);

        [PreserveSig]
        int OnDeviceAdded([MarshalAs(UnmanagedType.LPWStr)] string pwstrDeviceId);

        [PreserveSig]
        int OnDeviceRemoved([MarshalAs(UnmanagedType.LPWStr)] string pwstrDeviceId);

        [PreserveSig]
        int OnDefaultDeviceChanged(EDataFlow flow, ERole role, [MarshalAs(UnmanagedType.LPWStr)] string pwstrDefaultDeviceId);

        [PreserveSig]
        int OnPropertyValueChanged([MarshalAs(UnmanagedType.LPWStr)] string pwstrDeviceId, PROPERTYKEY key);
    }

    [ComImport]
    [Guid("F8679F50-850A-41CF-9C72-430F290290C8")]
    [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IPolicyConfig
    {
        [PreserveSig]
        int GetMixFormat([MarshalAs(UnmanagedType.LPWStr)] string pszDeviceName, out IntPtr ppFormat);

        [PreserveSig]
        int GetDeviceFormat([MarshalAs(UnmanagedType.LPWStr)] string pszDeviceName, int bDefault, out IntPtr ppFormat);

        [PreserveSig]
        int ResetDeviceFormat([MarshalAs(UnmanagedType.LPWStr)] string pszDeviceName);

        [PreserveSig]
        int SetDeviceFormat([MarshalAs(UnmanagedType.LPWStr)] string pszDeviceName, IntPtr pEndpointFormat, IntPtr mixFormat);

        [PreserveSig]
        int GetProcessingPeriod([MarshalAs(UnmanagedType.LPWStr)] string pszDeviceName, int bDefault, out long pmftDefaultPeriod, out long pmftMinimumPeriod);

        [PreserveSig]
        int SetProcessingPeriod([MarshalAs(UnmanagedType.LPWStr)] string pszDeviceName, ref long pmftPeriod);

        [PreserveSig]
        int GetShareMode([MarshalAs(UnmanagedType.LPWStr)] string pszDeviceName, out IntPtr pMode);

        [PreserveSig]
        int SetShareMode([MarshalAs(UnmanagedType.LPWStr)] string pszDeviceName, IntPtr mode);

        [PreserveSig]
        int GetPropertyValue([MarshalAs(UnmanagedType.LPWStr)] string pszDeviceName, ref PROPERTYKEY key, out PROPVARIANT pv);

        [PreserveSig]
        int SetPropertyValue([MarshalAs(UnmanagedType.LPWStr)] string pszDeviceName, ref PROPERTYKEY key, ref PROPVARIANT pv);

        [PreserveSig]
        int SetDefaultEndpoint([MarshalAs(UnmanagedType.LPWStr)] string wszDeviceId, ERole eRole);

        [PreserveSig]
        int SetEndpointVisibility([MarshalAs(UnmanagedType.LPWStr)] string pszDeviceName, int bVisible);
    }

    public sealed class AudioDeviceInfo
    {
        public string Id { get; set; }
        public string Name { get; set; }
        public string Type { get; set; }
        public EDataFlow Flow { get; set; }
        public bool Default { get; set; }
        public bool DefaultCommunication { get; set; }
        public string State { get; set; }
    }

    public static class CoreAudioApi
    {
        private const uint STGM_READ = 0x00000000;
        private const ushort VT_LPWSTR = 31;

        private static readonly PROPERTYKEY PKEY_Device_FriendlyName = new PROPERTYKEY
        {
            fmtid = new Guid("A45C254E-DF1C-4EFD-8020-67D146A850E0"),
            pid = 14
        };

        [DllImport("ole32.dll")]
        private static extern int PropVariantClear(ref PROPVARIANT pvar);

        internal static IMMDeviceEnumerator CreateEnumerator()
        {
            return (IMMDeviceEnumerator)new MMDeviceEnumeratorComObject();
        }

        internal static string GetDeviceFriendlyName(IMMDevice device)
        {
            if (device == null) return string.Empty;
            IPropertyStore store = null;
            PROPVARIANT pv = new PROPVARIANT();
            try
            {
                int hr = device.OpenPropertyStore(STGM_READ, out store);
                if (hr != 0 || store == null) return string.Empty;

                PROPERTYKEY key = PKEY_Device_FriendlyName;
                hr = store.GetValue(ref key, out pv);
                if (hr == 0 && pv.vt == VT_LPWSTR && pv.ptr != IntPtr.Zero)
                {
                    return Marshal.PtrToStringUni(pv.ptr) ?? string.Empty;
                }
            }
            catch
            {
                return string.Empty;
            }
            finally
            {
                try { PropVariantClear(ref pv); } catch { }
                if (store != null) Marshal.ReleaseComObject(store);
            }
            return string.Empty;
        }

        public static string GetDeviceNameById(string deviceId)
        {
            if (string.IsNullOrEmpty(deviceId)) return string.Empty;
            IMMDeviceEnumerator enumerator = null;
            IMMDevice device = null;
            try
            {
                enumerator = CreateEnumerator();
                if (enumerator.GetDevice(deviceId, out device) == 0 && device != null)
                {
                    string name = GetDeviceFriendlyName(device);
                    return string.IsNullOrEmpty(name) ? deviceId : name;
                }
            }
            catch
            {
                return deviceId;
            }
            finally
            {
                if (device != null) Marshal.ReleaseComObject(device);
                if (enumerator != null) Marshal.ReleaseComObject(enumerator);
            }
            return deviceId;
        }

        public static string GetDefaultDeviceId(EDataFlow flow, ERole role)
        {
            IMMDeviceEnumerator enumerator = null;
            IMMDevice device = null;
            try
            {
                enumerator = CreateEnumerator();
                if (enumerator.GetDefaultAudioEndpoint(flow, role, out device) == 0 && device != null)
                {
                    string id;
                    if (device.GetId(out id) == 0)
                    {
                        return id ?? string.Empty;
                    }
                }
            }
            catch
            {
                return string.Empty;
            }
            finally
            {
                if (device != null) Marshal.ReleaseComObject(device);
                if (enumerator != null) Marshal.ReleaseComObject(enumerator);
            }
            return string.Empty;
        }

        public static bool IsDeviceActive(string deviceId)
        {
            if (string.IsNullOrEmpty(deviceId)) return false;
            IMMDeviceEnumerator enumerator = null;
            IMMDevice device = null;
            try
            {
                enumerator = CreateEnumerator();
                if (enumerator.GetDevice(deviceId, out device) == 0 && device != null)
                {
                    uint state;
                    if (device.GetState(out state) == 0)
                    {
                        return (state & (uint)DeviceState.Active) != 0;
                    }
                }
            }
            catch
            {
                return false;
            }
            finally
            {
                if (device != null) Marshal.ReleaseComObject(device);
                if (enumerator != null) Marshal.ReleaseComObject(enumerator);
            }
            return false;
        }

        public static List<AudioDeviceInfo> ListDevices(EDataFlow flow)
        {
            var results = new List<AudioDeviceInfo>();
            if (flow == EDataFlow.eAll)
            {
                results.AddRange(ListDevices(EDataFlow.eCapture));
                results.AddRange(ListDevices(EDataFlow.eRender));
                return results;
            }

            string defaultConsole = GetDefaultDeviceId(flow, ERole.eConsole);
            string defaultComm = GetDefaultDeviceId(flow, ERole.eCommunications);

            IMMDeviceEnumerator enumerator = null;
            IMMDeviceCollection collection = null;
            try
            {
                enumerator = CreateEnumerator();
                int hr = enumerator.EnumAudioEndpoints(flow, (uint)DeviceState.Active, out collection);
                if (hr != 0 || collection == null) return results;

                uint count;
                if (collection.GetCount(out count) != 0) return results;

                for (uint i = 0; i < count; i++)
                {
                    IMMDevice dev = null;
                    try
                    {
                        if (collection.Item(i, out dev) == 0 && dev != null)
                        {
                            string id;
                            uint state;
                            dev.GetId(out id);
                            dev.GetState(out state);
                            string name = GetDeviceFriendlyName(dev);

                            results.Add(new AudioDeviceInfo
                            {
                                Id = id ?? string.Empty,
                                Name = string.IsNullOrEmpty(name) ? (id ?? string.Empty) : name,
                                Type = flow == EDataFlow.eCapture ? "Recording" : "Playback",
                                Flow = flow,
                                Default = string.Equals(id, defaultConsole, StringComparison.OrdinalIgnoreCase),
                                DefaultCommunication = string.Equals(id, defaultComm, StringComparison.OrdinalIgnoreCase),
                                State = ((DeviceState)state).ToString()
                            });
                        }
                    }
                    finally
                    {
                        if (dev != null) Marshal.ReleaseComObject(dev);
                    }
                }
            }
            finally
            {
                if (collection != null) Marshal.ReleaseComObject(collection);
                if (enumerator != null) Marshal.ReleaseComObject(enumerator);
            }
            return results;
        }

        public static int SetDefaultEndpoint(string deviceId, ERole role)
        {
            if (string.IsNullOrEmpty(deviceId)) return -1;
            IPolicyConfig policy = null;
            try
            {
                policy = (IPolicyConfig)new PolicyConfigClientComObject();
                return policy.SetDefaultEndpoint(deviceId, role);
            }
            finally
            {
                if (policy != null) Marshal.ReleaseComObject(policy);
            }
        }
    }

    internal enum AudioEventKind
    {
        DeviceAdded,
        DeviceRemoved,
        DeviceStateChanged,
        DefaultDeviceChanged,
        Resync
    }

    internal sealed class AudioEvent
    {
        public AudioEventKind Kind;
        public string DeviceId;
        public uint NewState;
        public EDataFlow Flow;
        public ERole Role;
        public DateTime TimestampUtc;
    }

    internal sealed class FlowGuardState
    {
        public EDataFlow Flow;
        public string Label;
        public bool Enabled;
        public string PreferredPattern;
        public string LockedConsoleId;
        public string LockedCommId;
        public Dictionary<string, DateTime> KnownDevices = new Dictionary<string, DateTime>(StringComparer.OrdinalIgnoreCase);
    }

    [ComVisible(true)]
    [ClassInterface(ClassInterfaceType.None)]
    internal sealed class NotificationBridge : IMMNotificationClient
    {
        private readonly ConcurrentQueue<AudioEvent> _queue;
        private readonly AutoResetEvent _signal;

        public NotificationBridge(ConcurrentQueue<AudioEvent> queue, AutoResetEvent signal)
        {
            _queue = queue;
            _signal = signal;
        }

        public int OnDeviceStateChanged(string pwstrDeviceId, uint dwNewState)
        {
            _queue.Enqueue(new AudioEvent
            {
                Kind = AudioEventKind.DeviceStateChanged,
                DeviceId = pwstrDeviceId ?? string.Empty,
                NewState = dwNewState,
                TimestampUtc = DateTime.UtcNow
            });
            _signal.Set();
            return 0;
        }

        public int OnDeviceAdded(string pwstrDeviceId)
        {
            _queue.Enqueue(new AudioEvent
            {
                Kind = AudioEventKind.DeviceAdded,
                DeviceId = pwstrDeviceId ?? string.Empty,
                TimestampUtc = DateTime.UtcNow
            });
            _signal.Set();
            return 0;
        }

        public int OnDeviceRemoved(string pwstrDeviceId)
        {
            _queue.Enqueue(new AudioEvent
            {
                Kind = AudioEventKind.DeviceRemoved,
                DeviceId = pwstrDeviceId ?? string.Empty,
                TimestampUtc = DateTime.UtcNow
            });
            _signal.Set();
            return 0;
        }

        public int OnDefaultDeviceChanged(EDataFlow flow, ERole role, string pwstrDefaultDeviceId)
        {
            _queue.Enqueue(new AudioEvent
            {
                Kind = AudioEventKind.DefaultDeviceChanged,
                Flow = flow,
                Role = role,
                DeviceId = pwstrDefaultDeviceId ?? string.Empty,
                TimestampUtc = DateTime.UtcNow
            });
            _signal.Set();
            return 0;
        }

        public int OnPropertyValueChanged(string pwstrDeviceId, PROPERTYKEY key)
        {
            return 0;
        }
    }

    public sealed class AudioGuardEngine : IDisposable
    {
        private readonly object _sync = new object();
        private readonly object _logLock = new object();
        private readonly ConcurrentQueue<AudioEvent> _queue = new ConcurrentQueue<AudioEvent>();
        private readonly AutoResetEvent _signal = new AutoResetEvent(false);
        private readonly ManualResetEvent _stop = new ManualResetEvent(false);

        private readonly FlowGuardState _capture;
        private readonly FlowGuardState _render;

        private readonly string _logPath;
        private readonly string _statePath;
        private readonly string _version;
        private readonly int _pid;
        private readonly DateTime _startedUtc;

        private int _arrivalGraceSeconds;
        private DateTime _pausedUntilUtc = DateTime.MinValue;
        private int _revertsCount;
        private DateTime _lastRevertUtc = DateTime.MinValue;
        private string _lastEventSummary = "Initialized";

        private IMMDeviceEnumerator _enumerator;
        private NotificationBridge _bridge;
        private Thread _worker;
        private bool _disposed;

        public AudioGuardEngine(
            bool guardCapture,
            bool guardPlayback,
            string preferredMic,
            string preferredSpeaker,
            int arrivalGraceSeconds,
            string logPath,
            string statePath,
            string version,
            int pid)
        {
            _capture = new FlowGuardState
            {
                Flow = EDataFlow.eCapture,
                Label = "Recording",
                Enabled = guardCapture,
                PreferredPattern = preferredMic ?? string.Empty
            };
            _render = new FlowGuardState
            {
                Flow = EDataFlow.eRender,
                Label = "Playback",
                Enabled = guardPlayback,
                PreferredPattern = preferredSpeaker ?? string.Empty
            };
            _arrivalGraceSeconds = Math.Max(3, arrivalGraceSeconds);
            _logPath = logPath;
            _statePath = statePath;
            _version = version;
            _pid = pid;
            _startedUtc = DateTime.UtcNow;
        }

        public bool IsPaused
        {
            get
            {
                lock (_sync)
                {
                    if (_pausedUntilUtc == DateTime.MinValue) return false;
                    if (_pausedUntilUtc == DateTime.MaxValue) return true;
                    if (DateTime.UtcNow >= _pausedUntilUtc)
                    {
                        _pausedUntilUtc = DateTime.MinValue;
                        return false;
                    }
                    return true;
                }
            }
        }

        public DateTime PausedUntilUtc
        {
            get { lock (_sync) { return _pausedUntilUtc; } }
        }

        public bool GuardCapture
        {
            get { lock (_sync) { return _capture.Enabled; } }
            set
            {
                lock (_sync)
                {
                    _capture.Enabled = value;
                }
                Log("INFO", "Guard Microphones set to " + value);
                RequestResync();
            }
        }

        public bool GuardPlayback
        {
            get { lock (_sync) { return _render.Enabled; } }
            set
            {
                lock (_sync)
                {
                    _render.Enabled = value;
                }
                Log("INFO", "Guard Speakers/Headphones set to " + value);
                RequestResync();
            }
        }

        public int RevertsCount
        {
            get { lock (_sync) { return _revertsCount; } }
        }

        public string GetLockedCaptureName()
        {
            lock (_sync)
            {
                return string.IsNullOrEmpty(_capture.LockedConsoleId)
                    ? "(none)"
                    : CoreAudioApi.GetDeviceNameById(_capture.LockedConsoleId);
            }
        }

        public string GetLockedPlaybackName()
        {
            lock (_sync)
            {
                return string.IsNullOrEmpty(_render.LockedConsoleId)
                    ? "(none)"
                    : CoreAudioApi.GetDeviceNameById(_render.LockedConsoleId);
            }
        }

        public void Start()
        {
            Log("INFO", string.Format(
                "Sound Guard v{0} starting (PID={1}, Capture={2}, Playback={3}, PreferredMic='{4}', PreferredSpeaker='{5}', Grace={6}s)",
                _version, _pid, _capture.Enabled, _render.Enabled,
                _capture.PreferredPattern, _render.PreferredPattern, _arrivalGraceSeconds));

            InitializeFlow(_capture);
            InitializeFlow(_render);

            _enumerator = CoreAudioApi.CreateEnumerator();
            _bridge = new NotificationBridge(_queue, _signal);
            int hr = _enumerator.RegisterEndpointNotificationCallback(_bridge);
            if (hr != 0)
            {
                Log("ERROR", "RegisterEndpointNotificationCallback failed with HRESULT 0x" + hr.ToString("X8"));
                throw Marshal.GetExceptionForHR(hr);
            }

            WriteStateFile();

            _worker = new Thread(WorkerLoop);
            _worker.IsBackground = true;
            _worker.Name = "SoundGuardEventWorker";
            _worker.SetApartmentState(ApartmentState.MTA);
            _worker.Start();

            Log("INFO", "Event-driven Core Audio listener registered.");
        }

        public void Pause(int minutes)
        {
            lock (_sync)
            {
                _pausedUntilUtc = minutes <= 0
                    ? DateTime.MaxValue
                    : DateTime.UtcNow.AddMinutes(minutes);
                _lastEventSummary = minutes <= 0
                    ? "Paused indefinitely"
                    : string.Format("Paused for {0} min", minutes);
            }
            Log("INFO", _lastEventSummary);
            WriteStateFile();
        }

        public void Resume()
        {
            lock (_sync)
            {
                _pausedUntilUtc = DateTime.MinValue;
                _lastEventSummary = "Resumed";
            }
            Log("INFO", "Guard resumed; syncing current defaults.");
            RequestResync();
        }

        public void RequestResync()
        {
            _queue.Enqueue(new AudioEvent
            {
                Kind = AudioEventKind.Resync,
                TimestampUtc = DateTime.UtcNow
            });
            _signal.Set();
        }

        private void InitializeFlow(FlowGuardState state)
        {
            var devices = CoreAudioApi.ListDevices(state.Flow);
            lock (_sync)
            {
                state.KnownDevices.Clear();
                foreach (var d in devices)
                {
                    state.KnownDevices[d.Id] = DateTime.MinValue;
                }
                state.LockedConsoleId = CoreAudioApi.GetDefaultDeviceId(state.Flow, ERole.eConsole);
                state.LockedCommId = CoreAudioApi.GetDefaultDeviceId(state.Flow, ERole.eCommunications);
            }

            if (state.Enabled && !string.IsNullOrWhiteSpace(state.PreferredPattern))
            {
                EnforcePreferred(state, devices);
            }

            Log("INFO", string.Format(
                "[{0}] Initialized {1} active device(s). Locked Default='{2}', Comm='{3}'",
                state.Label,
                devices.Count,
                CoreAudioApi.GetDeviceNameById(state.LockedConsoleId),
                CoreAudioApi.GetDeviceNameById(state.LockedCommId)));
        }

        private void WorkerLoop()
        {
            WaitHandle[] handles = new WaitHandle[] { _stop, _signal };
            while (true)
            {
                int timeout = Timeout.Infinite;
                lock (_sync)
                {
                    if (_pausedUntilUtc != DateTime.MinValue && _pausedUntilUtc != DateTime.MaxValue)
                    {
                        double remainingMs = (_pausedUntilUtc - DateTime.UtcNow).TotalMilliseconds;
                        timeout = remainingMs <= 0 ? 0 : (int)Math.Min(remainingMs + 250, 60000);
                    }
                }

                int idx = WaitHandle.WaitAny(handles, timeout);
                if (idx == 0)
                {
                    break;
                }

                if (idx == WaitHandle.WaitTimeout)
                {
                    // Timed pause expired
                    bool expired = false;
                    lock (_sync)
                    {
                        if (_pausedUntilUtc != DateTime.MinValue && _pausedUntilUtc != DateTime.MaxValue && DateTime.UtcNow >= _pausedUntilUtc)
                        {
                            _pausedUntilUtc = DateTime.MinValue;
                            expired = true;
                        }
                    }
                    if (expired)
                    {
                        Log("INFO", "Timed pause expired; resuming guard.");
                        ResyncFlow(_capture);
                        ResyncFlow(_render);
                        WriteStateFile();
                    }
                }

                AudioEvent ev;
                while (_queue.TryDequeue(out ev))
                {
                    try
                    {
                        ProcessEvent(ev);
                    }
                    catch (Exception ex)
                    {
                        Log("ERROR", "Error processing audio event: " + ex.Message);
                    }
                }
            }
        }

        private void ProcessEvent(AudioEvent ev)
        {
            if (ev.Kind == AudioEventKind.Resync)
            {
                ResyncFlow(_capture);
                ResyncFlow(_render);
                WriteStateFile();
                return;
            }

            if (ev.Kind == AudioEventKind.DeviceRemoved)
            {
                RemoveKnownDevice(ev.DeviceId);
                return;
            }

            if (ev.Kind == AudioEventKind.DeviceStateChanged)
            {
                if ((ev.NewState & (uint)DeviceState.Active) == 0)
                {
                    RemoveKnownDevice(ev.DeviceId);
                    return;
                }

                MarkDeviceArrival(ev.DeviceId, ev.TimestampUtc);
                if (!IsPaused)
                {
                    CheckPreferredOnArrival(_capture, ev.DeviceId);
                    CheckPreferredOnArrival(_render, ev.DeviceId);
                }
                WriteStateFile();
                return;
            }

            if (ev.Kind == AudioEventKind.DeviceAdded)
            {
                MarkDeviceArrival(ev.DeviceId, ev.TimestampUtc);
                return;
            }

            if (ev.Kind == AudioEventKind.DefaultDeviceChanged)
            {
                FlowGuardState state = ev.Flow == EDataFlow.eCapture ? _capture : _render;
                HandleDefaultChanged(state, ev.Role, ev.DeviceId, ev.TimestampUtc);
                WriteStateFile();
            }
        }

        private void RemoveKnownDevice(string deviceId)
        {
            if (string.IsNullOrEmpty(deviceId)) return;
            bool removedCap = false;
            bool removedRen = false;
            lock (_sync)
            {
                removedCap = _capture.KnownDevices.Remove(deviceId);
                removedRen = _render.KnownDevices.Remove(deviceId);
            }
            if (removedCap || removedRen)
            {
                Log("INFO", string.Format("Device disconnected/inactive: {0}", CoreAudioApi.GetDeviceNameById(deviceId)));
            }
        }

        private void MarkDeviceArrival(string deviceId, DateTime nowUtc)
        {
            if (string.IsNullOrEmpty(deviceId)) return;
            // Determine which flow this device belongs to by refreshing active lists
            var capDevices = CoreAudioApi.ListDevices(EDataFlow.eCapture);
            foreach (var d in capDevices)
            {
                if (string.Equals(d.Id, deviceId, StringComparison.OrdinalIgnoreCase))
                {
                    lock (_sync)
                    {
                        if (!_capture.KnownDevices.ContainsKey(deviceId))
                        {
                            _capture.KnownDevices[deviceId] = nowUtc;
                            Log("INFO", string.Format("[Recording] Device arrived: '{0}'", d.Name));
                        }
                    }
                    return;
                }
            }

            var renDevices = CoreAudioApi.ListDevices(EDataFlow.eRender);
            foreach (var d in renDevices)
            {
                if (string.Equals(d.Id, deviceId, StringComparison.OrdinalIgnoreCase))
                {
                    lock (_sync)
                    {
                        if (!_render.KnownDevices.ContainsKey(deviceId))
                        {
                            _render.KnownDevices[deviceId] = nowUtc;
                            Log("INFO", string.Format("[Playback] Device arrived: '{0}'", d.Name));
                        }
                    }
                    return;
                }
            }
        }

        private void CheckPreferredOnArrival(FlowGuardState state, string deviceId)
        {
            if (!state.Enabled || string.IsNullOrWhiteSpace(state.PreferredPattern)) return;
            var devices = CoreAudioApi.ListDevices(state.Flow);
            EnforcePreferred(state, devices);
        }

        private void EnforcePreferred(FlowGuardState state, List<AudioDeviceInfo> devices)
        {
            AudioDeviceInfo target = FindPreferredDevice(devices, state.PreferredPattern);
            if (target == null) return;

            string currentConsole = CoreAudioApi.GetDefaultDeviceId(state.Flow, ERole.eConsole);
            string currentComm = CoreAudioApi.GetDefaultDeviceId(state.Flow, ERole.eCommunications);

            if (!string.Equals(currentConsole, target.Id, StringComparison.OrdinalIgnoreCase))
            {
                RevertEndpointWithRetry(state, target.Id, ERole.eConsole, "preferred device policy");
                CoreAudioApi.SetDefaultEndpoint(target.Id, ERole.eMultimedia);
            }
            if (!string.Equals(currentComm, target.Id, StringComparison.OrdinalIgnoreCase))
            {
                RevertEndpointWithRetry(state, target.Id, ERole.eCommunications, "preferred device policy");
            }

            lock (_sync)
            {
                state.LockedConsoleId = target.Id;
                state.LockedCommId = target.Id;
            }
        }

        private static AudioDeviceInfo FindPreferredDevice(List<AudioDeviceInfo> devices, string pattern)
        {
            if (string.IsNullOrWhiteSpace(pattern)) return null;
            foreach (var d in devices)
            {
                if (string.Equals(d.Name, pattern, StringComparison.OrdinalIgnoreCase)) return d;
            }
            foreach (var d in devices)
            {
                if (d.Name.IndexOf(pattern, StringComparison.OrdinalIgnoreCase) >= 0) return d;
            }
            return null;
        }

        private void ResyncFlow(FlowGuardState state)
        {
            var devices = CoreAudioApi.ListDevices(state.Flow);
            lock (_sync)
            {
                foreach (var d in devices)
                {
                    if (!state.KnownDevices.ContainsKey(d.Id))
                    {
                        state.KnownDevices[d.Id] = DateTime.MinValue;
                    }
                }
                state.LockedConsoleId = CoreAudioApi.GetDefaultDeviceId(state.Flow, ERole.eConsole);
                state.LockedCommId = CoreAudioApi.GetDefaultDeviceId(state.Flow, ERole.eCommunications);
            }

            if (state.Enabled && !IsPaused && !string.IsNullOrWhiteSpace(state.PreferredPattern))
            {
                EnforcePreferred(state, devices);
            }
        }

        private void HandleDefaultChanged(FlowGuardState state, ERole role, string newId, DateTime nowUtc)
        {
            if (string.IsNullOrEmpty(newId)) return;

            // Ignore multimedia echo if handled alongside console; still protect multimedia if it diverges alone
            bool isComm = (role == ERole.eCommunications);
            string newName = CoreAudioApi.GetDeviceNameById(newId);

            if (!state.Enabled || IsPaused)
            {
                lock (_sync)
                {
                    if (!state.KnownDevices.ContainsKey(newId))
                    {
                        state.KnownDevices[newId] = nowUtc;
                    }
                    if (isComm) state.LockedCommId = newId;
                    else if (role == ERole.eConsole) state.LockedConsoleId = newId;
                }
                return;
            }

            // Mode 1: Preferred device lock
            if (!string.IsNullOrWhiteSpace(state.PreferredPattern))
            {
                var devices = CoreAudioApi.ListDevices(state.Flow);
                AudioDeviceInfo preferred = FindPreferredDevice(devices, state.PreferredPattern);
                if (preferred != null)
                {
                    if (!string.Equals(newId, preferred.Id, StringComparison.OrdinalIgnoreCase))
                    {
                        Log("INFO", string.Format(
                            "[{0}] Blocked switch to '{1}' ({2}); restoring preferred '{3}'.",
                            state.Label, newName, role, preferred.Name));
                        RevertEndpointWithRetry(state, preferred.Id, role, "preferred lock");
                        if (role == ERole.eConsole)
                        {
                            CoreAudioApi.SetDefaultEndpoint(preferred.Id, ERole.eMultimedia);
                        }
                    }
                    lock (_sync)
                    {
                        state.LockedConsoleId = preferred.Id;
                        state.LockedCommId = preferred.Id;
                    }
                    return;
                }
            }

            // Mode 2: Smart auto-guard
            string lockedId;
            bool isNewArrival = false;
            lock (_sync)
            {
                lockedId = isComm ? state.LockedCommId : state.LockedConsoleId;

                if (string.Equals(newId, lockedId, StringComparison.OrdinalIgnoreCase))
                {
                    return;
                }

                DateTime arrivedAt;
                if (!state.KnownDevices.TryGetValue(newId, out arrivedAt))
                {
                    // Default changed before OnDeviceAdded/OnDeviceStateChanged arrived -> brand new arrival
                    state.KnownDevices[newId] = nowUtc;
                    isNewArrival = true;
                }
                else if (arrivedAt != DateTime.MinValue && (nowUtc - arrivedAt).TotalSeconds <= _arrivalGraceSeconds)
                {
                    isNewArrival = true;
                }
            }

            if (string.IsNullOrEmpty(lockedId) || !CoreAudioApi.IsDeviceActive(lockedId))
            {
                lock (_sync)
                {
                    if (isComm) state.LockedCommId = newId;
                    else if (role == ERole.eConsole) state.LockedConsoleId = newId;
                    _lastEventSummary = string.Format("Adopted '{0}' (previous device unavailable)", newName);
                }
                Log("INFO", string.Format("[{0}] Previous locked device unavailable; adopted '{1}' ({2}).", state.Label, newName, role));
                return;
            }

            if (isNewArrival)
            {
                string lockedName = CoreAudioApi.GetDeviceNameById(lockedId);
                Log("INFO", string.Format(
                    "[{0}] Blocked USB auto-switch to newly arrived '{1}' ({2}); reverting to '{3}'.",
                    state.Label, newName, role, lockedName));
                RevertEndpointWithRetry(state, lockedId, role, "USB arrival guard");
                if (role == ERole.eConsole)
                {
                    CoreAudioApi.SetDefaultEndpoint(lockedId, ERole.eMultimedia);
                }
            }
            else
            {
                lock (_sync)
                {
                    if (isComm) state.LockedCommId = newId;
                    else if (role == ERole.eConsole) state.LockedConsoleId = newId;
                    _lastEventSummary = string.Format("Adopted manual switch to '{0}'", newName);
                }
                Log("INFO", string.Format("[{0}] Adopted manual switch to '{1}' ({2}).", state.Label, newName, role));
            }
        }

        private void RevertEndpointWithRetry(FlowGuardState state, string targetId, ERole role, string reason)
        {
            int hr = -1;
            for (int attempt = 1; attempt <= 2; attempt++)
            {
                hr = CoreAudioApi.SetDefaultEndpoint(targetId, role);
                if (hr == 0)
                {
                    lock (_sync)
                    {
                        _revertsCount++;
                        _lastRevertUtc = DateTime.UtcNow;
                        _lastEventSummary = string.Format("Reverted {0} ({1}) via {2}", state.Label, role, reason);
                    }
                    return;
                }
                Thread.Sleep(150);
            }
            Log("WARN", string.Format("[{0}] SetDefaultEndpoint({1}) returned HRESULT 0x{2:X8}", state.Label, role, hr));
        }

        public void Log(string level, string message)
        {
            if (string.IsNullOrEmpty(_logPath)) return;
            try
            {
                lock (_logLock)
                {
                    string dir = Path.GetDirectoryName(_logPath);
                    if (!string.IsNullOrEmpty(dir) && !Directory.Exists(dir))
                    {
                        Directory.CreateDirectory(dir);
                    }

                    if (File.Exists(_logPath))
                    {
                        var info = new FileInfo(_logPath);
                        if (info.Length > 1024 * 1024)
                        {
                            string backup = _logPath + ".1";
                            if (File.Exists(backup)) File.Delete(backup);
                            File.Move(_logPath, backup);
                        }
                    }

                    string line = string.Format("{0:yyyy-MM-dd HH:mm:ss.fff} [{1}] {2}{3}",
                        DateTime.Now, level, message, Environment.NewLine);
                    File.AppendAllText(_logPath, line, Encoding.UTF8);
                }
            }
            catch
            {
                // Avoid crashing audio guard if log file is momentarily locked
            }
        }

        private static string EscapeJson(string s)
        {
            if (string.IsNullOrEmpty(s)) return string.Empty;
            return s.Replace("\\", "\\\\").Replace("\"", "\\\"").Replace("\r", "").Replace("\n", " ");
        }

        public void WriteStateFile()
        {
            if (string.IsNullOrEmpty(_statePath)) return;
            try
            {
                string json;
                lock (_sync)
                {
                    bool paused = IsPaused;
                    string pausedUntil = paused
                        ? (_pausedUntilUtc == DateTime.MaxValue ? "indefinite" : _pausedUntilUtc.ToString("o"))
                        : "";
                    string lastRevert = _lastRevertUtc == DateTime.MinValue ? "" : _lastRevertUtc.ToString("o");

                    var sb = new StringBuilder();
                    sb.AppendLine("{");
                    sb.AppendFormat("  \"version\": \"{0}\",\r\n", EscapeJson(_version));
                    sb.AppendFormat("  \"pid\": {0},\r\n", _pid);
                    sb.AppendFormat("  \"startedUtc\": \"{0}\",\r\n", _startedUtc.ToString("o"));
                    sb.AppendFormat("  \"updatedUtc\": \"{0}\",\r\n", DateTime.UtcNow.ToString("o"));
                    sb.AppendFormat("  \"paused\": {0},\r\n", paused ? "true" : "false");
                    sb.AppendFormat("  \"pausedUntilUtc\": \"{0}\",\r\n", EscapeJson(pausedUntil));
                    sb.AppendFormat("  \"guardCapture\": {0},\r\n", _capture.Enabled ? "true" : "false");
                    sb.AppendFormat("  \"guardPlayback\": {0},\r\n", _render.Enabled ? "true" : "false");
                    sb.AppendFormat("  \"preferredMic\": \"{0}\",\r\n", EscapeJson(_capture.PreferredPattern));
                    sb.AppendFormat("  \"preferredSpeaker\": \"{0}\",\r\n", EscapeJson(_render.PreferredPattern));
                    sb.AppendFormat("  \"lockedCaptureId\": \"{0}\",\r\n", EscapeJson(_capture.LockedConsoleId));
                    sb.AppendFormat("  \"lockedCaptureName\": \"{0}\",\r\n", EscapeJson(CoreAudioApi.GetDeviceNameById(_capture.LockedConsoleId)));
                    sb.AppendFormat("  \"lockedCaptureCommId\": \"{0}\",\r\n", EscapeJson(_capture.LockedCommId));
                    sb.AppendFormat("  \"lockedCaptureCommName\": \"{0}\",\r\n", EscapeJson(CoreAudioApi.GetDeviceNameById(_capture.LockedCommId)));
                    sb.AppendFormat("  \"lockedPlaybackId\": \"{0}\",\r\n", EscapeJson(_render.LockedConsoleId));
                    sb.AppendFormat("  \"lockedPlaybackName\": \"{0}\",\r\n", EscapeJson(CoreAudioApi.GetDeviceNameById(_render.LockedConsoleId)));
                    sb.AppendFormat("  \"lockedPlaybackCommId\": \"{0}\",\r\n", EscapeJson(_render.LockedCommId));
                    sb.AppendFormat("  \"lockedPlaybackCommName\": \"{0}\",\r\n", EscapeJson(CoreAudioApi.GetDeviceNameById(_render.LockedCommId)));
                    sb.AppendFormat("  \"revertsCount\": {0},\r\n", _revertsCount);
                    sb.AppendFormat("  \"lastRevertUtc\": \"{0}\",\r\n", EscapeJson(lastRevert));
                    sb.AppendFormat("  \"lastEvent\": \"{0}\"\r\n", EscapeJson(_lastEventSummary));
                    sb.AppendLine("}");
                    json = sb.ToString();
                }

                string dir = Path.GetDirectoryName(_statePath);
                if (!string.IsNullOrEmpty(dir) && !Directory.Exists(dir))
                {
                    Directory.CreateDirectory(dir);
                }
                File.WriteAllText(_statePath, json, Encoding.UTF8);
            }
            catch
            {
                // Ignore transient file contention on state snapshot
            }
        }

        public void Dispose()
        {
            if (_disposed) return;
            _disposed = true;

            _stop.Set();
            if (_worker != null && _worker.IsAlive)
            {
                _worker.Join(2000);
            }

            if (_enumerator != null && _bridge != null)
            {
                try { _enumerator.UnregisterEndpointNotificationCallback(_bridge); } catch { }
            }
            if (_enumerator != null)
            {
                try { Marshal.ReleaseComObject(_enumerator); } catch { }
                _enumerator = null;
            }

            Log("INFO", "Sound Guard stopped cleanly.");
            _signal.Dispose();
            _stop.Dispose();
        }
    }
}
'@

    Add-Type -TypeDefinition $csharpSource -Language CSharp
}

function Test-SoundGuardRunning {
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    $existing = $null
    try {
        if ([System.Threading.Mutex]::TryOpenExisting($script:MutexName, [ref]$existing)) {
            $existing.Dispose()
            return $true
        }
    } catch [System.UnauthorizedAccessException] {
        return $true
    }
    return $false
}

function Send-SoundGuardSignal {
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true)]
        [string]$EventName
    )

    $handle = $null
    try {
        if ([System.Threading.EventWaitHandle]::TryOpenExisting($EventName, [ref]$handle)) {
            [void]$handle.Set()
            $handle.Dispose()
            return $true
        }
    } catch {
        return $false
    }
    return $false
}

function Stop-SoundGuardInstance {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Internal CLI stop handler.')]
    [CmdletBinding()]
    param()

    if (-not (Test-SoundGuardRunning)) {
        Write-Output 'Sound Guard is not currently running.'
        return
    }

    $signaled = Send-SoundGuardSignal -EventName $script:StopEventName
    if ($signaled) {
        $deadline = (Get-Date).AddSeconds(5)
        while ((Get-Date) -lt $deadline) {
            if (-not (Test-SoundGuardRunning)) {
                Write-Output 'Sound Guard stopped cleanly.'
                return
            }
            Start-Sleep -Milliseconds 150
        }
    }

    # Fallback: stop by recorded PID in state.json if still alive
    if (Test-Path -LiteralPath $script:StatePath) {
        try {
            $state = Get-Content -LiteralPath $script:StatePath -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($null -ne $state.pid -and [int]$state.pid -ne $PID) {
                $proc = Get-Process -Id ([int]$state.pid) -ErrorAction SilentlyContinue
                if ($null -ne $proc -and $proc.ProcessName -like 'powershell*') {
                    Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue
                    Write-Output ('Stopped Sound Guard process (PID {0}).' -f $proc.Id)
                    return
                }
            }
        } catch {
            Write-Warning ('Fallback stop check failed: {0}' -f $_.Exception.Message)
        }
    }

    Write-Output 'Stop signal sent to Sound Guard.'
}

function Show-SoundGuardStatus {
    [CmdletBinding()]
    param()

    Add-CoreAudioType
    $running = Test-SoundGuardRunning
    $task = Get-ScheduledTask -TaskName $script:TaskName -ErrorAction SilentlyContinue

    Write-Output ('Sound Guard v{0}' -f $script:AppVersion)
    Write-Output ('  Status        : {0}' -f $(if ($running) { 'Running' } else { 'Stopped' }))
    Write-Output ('  Startup Task  : {0}' -f $(if ($null -ne $task) { "Installed ($($task.State))" } else { 'Not installed' }))
    Write-Output ('  Config File   : {0}' -f $ConfigPath)
    Write-Output ('  Log File      : {0}' -f $script:LogPath)

    if ($running -and (Test-Path -LiteralPath $script:StatePath)) {
        try {
            $state = Get-Content -LiteralPath $script:StatePath -Raw -Encoding UTF8 | ConvertFrom-Json
            Write-Output ('  PID           : {0}' -f $state.pid)
            if ($state.paused) {
                $untilText = if ($state.pausedUntilUtc -eq 'indefinite') { 'Indefinitely' } else { $state.pausedUntilUtc }
                Write-Output ('  Guard State   : Paused ({0})' -f $untilText)
            } else {
                Write-Output '  Guard State   : Active'
            }
            Write-Output ('  Guard Mic     : {0}' -f $state.guardCapture)
            if ($state.guardCapture) {
                Write-Output ('    Locked Mic  : {0}' -f $state.lockedCaptureName)
                if ($state.lockedCaptureCommName -and ($state.lockedCaptureCommName -ne $state.lockedCaptureName)) {
                    Write-Output ('    Locked Comm : {0}' -f $state.lockedCaptureCommName)
                }
                if ($state.preferredMic) {
                    Write-Output ('    Preferred   : *{0}*' -f $state.preferredMic)
                }
            }
            Write-Output ('  Guard Output  : {0}' -f $state.guardPlayback)
            if ($state.guardPlayback) {
                Write-Output ('    Locked Out  : {0}' -f $state.lockedPlaybackName)
                if ($state.preferredSpeaker) {
                    Write-Output ('    Preferred   : *{0}*' -f $state.preferredSpeaker)
                }
            }
            Write-Output ('  Reverts Count : {0}' -f $state.revertsCount)
            if ($state.lastEvent) {
                Write-Output ('  Last Event    : {0}' -f $state.lastEvent)
            }
        } catch {
            Write-Warning ('Could not read state snapshot: {0}' -f $_.Exception.Message)
        }
    }

    $curCap = [SoundGuard.CoreAudio.CoreAudioApi]::GetDeviceNameById(
        [SoundGuard.CoreAudio.CoreAudioApi]::GetDefaultDeviceId(
            [SoundGuard.CoreAudio.EDataFlow]::eCapture,
            [SoundGuard.CoreAudio.ERole]::eConsole
        )
    )
    $curRen = [SoundGuard.CoreAudio.CoreAudioApi]::GetDeviceNameById(
        [SoundGuard.CoreAudio.CoreAudioApi]::GetDefaultDeviceId(
            [SoundGuard.CoreAudio.EDataFlow]::eRender,
            [SoundGuard.CoreAudio.ERole]::eConsole
        )
    )
    Write-Output ('  Current Mic   : {0}' -f $(if ($curCap) { $curCap } else { '(none)' }))
    Write-Output ('  Current Out   : {0}' -f $(if ($curRen) { $curRen } else { '(none)' }))
}

function Show-AudioDeviceList {
    [CmdletBinding()]
    param()

    Add-CoreAudioType
    $devices = [SoundGuard.CoreAudio.CoreAudioApi]::ListDevices([SoundGuard.CoreAudio.EDataFlow]::eAll)
    if ($devices.Count -eq 0) {
        Write-Output 'No active audio devices found.'
        return
    }

    $devices | Select-Object Type, Default, DefaultCommunication, Name, Id | Format-Table -AutoSize
}

function Install-SoundGuardScript {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Internal installer helper.')]
    [CmdletBinding()]
    [OutputType([string])]
    param()

    Initialize-AppDirectory
    $installedPath = Join-Path -Path $script:AppDataDir -ChildPath 'SoundGuard.ps1'
    if (-not [string]::Equals($PSCommandPath, $installedPath, [System.StringComparison]::OrdinalIgnoreCase)) {
        Copy-Item -LiteralPath $PSCommandPath -Destination $installedPath -Force
    }
    Unblock-File -LiteralPath $installedPath -ErrorAction SilentlyContinue
    return $installedPath
}

function Invoke-QuickInstall {
    [CmdletBinding()]
    param()

    Add-CoreAudioType
    Stop-SoundGuardInstance

    $curMic = [SoundGuard.CoreAudio.CoreAudioApi]::GetDeviceNameById(
        [SoundGuard.CoreAudio.CoreAudioApi]::GetDefaultDeviceId(
            [SoundGuard.CoreAudio.EDataFlow]::eCapture,
            [SoundGuard.CoreAudio.ERole]::eConsole
        )
    )
    $curOut = [SoundGuard.CoreAudio.CoreAudioApi]::GetDeviceNameById(
        [SoundGuard.CoreAudio.CoreAudioApi]::GetDefaultDeviceId(
            [SoundGuard.CoreAudio.EDataFlow]::eRender,
            [SoundGuard.CoreAudio.ERole]::eConsole
        )
    )

    $cfg = Get-DefaultConfig
    $cfg.guardCapture = $true
    $cfg.guardPlayback = $true
    $cfg.preferredMic = $curMic
    $cfg.preferredSpeaker = $curOut
    Initialize-AppDirectory
    Save-SoundGuardConfig -Path $ConfigPath -Config $cfg

    $installedScript = Install-SoundGuardScript
    Register-SoundGuardTask -ScriptPath $installedScript

    Start-Process -FilePath 'powershell.exe' -ArgumentList @(
        '-NoProfile',
        '-WindowStyle', 'Hidden',
        '-ExecutionPolicy', 'RemoteSigned',
        '-File', ('"{0}"' -f $installedScript)
    ) -WindowStyle Hidden

    Start-Sleep -Seconds 2

    Write-Output ''
    Write-Output 'Quick Install complete!'
    Show-SoundGuardStatus
    Write-Output ''
    Write-Output 'Sound Guard is now running in your system tray and will start at login.'
}

function Select-AudioDevicePrompt {
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory = $true)]
        [SoundGuard.CoreAudio.EDataFlow]$Flow,
        [Parameter(Mandatory = $true)]
        [string]$Label
    )

    $devices = [SoundGuard.CoreAudio.CoreAudioApi]::ListDevices($Flow)
    if ($devices.Count -eq 0) {
        Write-Information -MessageData ('No active {0} devices found. Using auto-guard mode.' -f $Label) -InformationAction Continue
        return @{ Enabled = $true; Preferred = '' }
    }

    Write-Information -MessageData '' -InformationAction Continue
    Write-Information -MessageData ('Select your preferred {0}:' -f $Label) -InformationAction Continue
    Write-Information -MessageData ('  [0] Auto-guard (protect whichever {0} is currently default)' -f $Label) -InformationAction Continue
    Write-Information -MessageData ('  [S] Skip (do not guard {0})' -f $Label) -InformationAction Continue

    $defaultIdx = 0
    for ($i = 0; $i -lt $devices.Count; $i++) {
        $num = $i + 1
        $tag = if ($devices[$i].Default) { '  <-- current default' } else { '' }
        if ($devices[$i].Default) {
            $defaultIdx = $num
        }
        Write-Information -MessageData ('  [{0}] {1}{2}' -f $num, $devices[$i].Name, $tag) -InformationAction Continue
    }

    Write-Information -MessageData '' -InformationAction Continue
    $prompt = if ($defaultIdx -gt 0) {
        "Enter choice (0-$($devices.Count), S to skip, Enter for [$defaultIdx])"
    } else {
        "Enter choice (0-$($devices.Count), S to skip, Enter for [0])"
    }

    while ($true) {
        $raw = Read-Host -Prompt $prompt
        if ([string]::IsNullOrWhiteSpace($raw)) {
            if ($defaultIdx -gt 0) {
                return @{ Enabled = $true; Preferred = $devices[$defaultIdx - 1].Name }
            }
            return @{ Enabled = $true; Preferred = '' }
        }
        $trimmed = $raw.Trim()
        if ($trimmed -match '^[Ss]$') {
            return @{ Enabled = $false; Preferred = '' }
        }
        $parsed = 0
        if ([int]::TryParse($trimmed, [ref]$parsed)) {
            if ($parsed -eq 0) {
                return @{ Enabled = $true; Preferred = '' }
            }
            if ($parsed -ge 1 -and $parsed -le $devices.Count) {
                return @{ Enabled = $true; Preferred = $devices[$parsed - 1].Name }
            }
        }
        Write-Information -MessageData ('Invalid choice. Enter 0-{0}, S to skip, or press Enter.' -f $devices.Count) -InformationAction Continue
    }
}

function Invoke-SetupInstall {
    [CmdletBinding()]
    param()

    Add-CoreAudioType
    Stop-SoundGuardInstance

    $cfg = Get-DefaultConfig

    $micChoice = Select-AudioDevicePrompt -Flow ([SoundGuard.CoreAudio.EDataFlow]::eCapture) -Label 'microphone (Input)'
    $cfg.guardCapture = [bool]$micChoice.Enabled
    $cfg.preferredMic = [string]$micChoice.Preferred

    $outChoice = Select-AudioDevicePrompt -Flow ([SoundGuard.CoreAudio.EDataFlow]::eRender) -Label 'speakers / headphones (Output)'
    $cfg.guardPlayback = [bool]$outChoice.Enabled
    $cfg.preferredSpeaker = [string]$outChoice.Preferred

    Initialize-AppDirectory
    Save-SoundGuardConfig -Path $ConfigPath -Config $cfg

    $installedScript = Install-SoundGuardScript
    Write-Output ''
    Register-SoundGuardTask -ScriptPath $installedScript

    Start-Process -FilePath 'powershell.exe' -ArgumentList @(
        '-NoProfile',
        '-WindowStyle', 'Hidden',
        '-ExecutionPolicy', 'RemoteSigned',
        '-File', ('"{0}"' -f $installedScript)
    ) -WindowStyle Hidden

    Start-Sleep -Seconds 2

    Write-Output ''
    Write-Output 'Setup Install complete!'
    Show-SoundGuardStatus
    Write-Output ''
    Write-Output 'Sound Guard is now running in your system tray and will start at login.'
}

function Register-SoundGuardTask {
    [CmdletBinding()]
    param(
        [string]$ScriptPath = $PSCommandPath
    )

    $argString = '-NoProfile -WindowStyle Hidden -ExecutionPolicy RemoteSigned -File "{0}"' -f $ScriptPath

    $action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument $argString
    $trigger = New-ScheduledTaskTrigger -AtLogOn -User ([System.Security.Principal.WindowsIdentity]::GetCurrent().Name)
    $settings = New-ScheduledTaskSettingsSet `
        -AllowStartIfOnBatteries `
        -DontStopIfGoingOnBatteries `
        -ExecutionTimeLimit ([TimeSpan]::Zero) `
        -MultipleInstances IgnoreNew `
        -RestartCount 3 `
        -RestartInterval (New-TimeSpan -Minutes 1)

    Register-ScheduledTask `
        -TaskName $script:TaskName `
        -Action $action `
        -Trigger $trigger `
        -Settings $settings `
        -Description 'Stops Windows from automatically switching default audio devices when USB devices are plugged in.' `
        -Force | Out-Null

    Write-Output ('Registered Task Scheduler task "{0}" to run at logon.' -f $script:TaskName)
    Write-Output ('Script path: {0}' -f $ScriptPath)
}

function Unregister-SoundGuardTask {
    [CmdletBinding()]
    param()

    $existing = Get-ScheduledTask -TaskName $script:TaskName -ErrorAction SilentlyContinue
    if ($null -ne $existing) {
        Unregister-ScheduledTask -TaskName $script:TaskName -Confirm:$false
        Write-Output ('Removed Task Scheduler task "{0}".' -f $script:TaskName)
    } else {
        Write-Output ('Task Scheduler task "{0}" was not installed.' -f $script:TaskName)
    }

    # Clean up legacy Startup folder copies if present
    foreach ($legacyName in @('sound_guard.bat', 'SoundGuard.bat')) {
        $legacyPath = Join-Path -Path $env:APPDATA -ChildPath ('Microsoft\Windows\Start Menu\Programs\Startup\' + $legacyName)
        if (Test-Path -LiteralPath $legacyPath) {
            Remove-Item -LiteralPath $legacyPath -Force -ErrorAction SilentlyContinue
            Write-Output ('Removed legacy Startup folder script: {0}' -f $legacyPath)
        }
    }
}

function New-TrayIconBitmap {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Creates an in-memory Drawing.Icon without changing system state.')]
    [CmdletBinding()]
    param(
        [bool]$Paused
    )

    $bmp = New-Object System.Drawing.Bitmap(16, 16)
    $gfx = [System.Drawing.Graphics]::FromImage($bmp)
    $gfx.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $gfx.Clear([System.Drawing.Color]::Transparent)

    $fillColor = if ($Paused) {
        [System.Drawing.Color]::FromArgb(255, 180, 130, 40)
    } else {
        [System.Drawing.Color]::FromArgb(255, 34, 160, 107)
    }

    $brush = New-Object System.Drawing.SolidBrush($fillColor)
    $pen = New-Object System.Drawing.Pen([System.Drawing.Color]::White, 1.5)

    # Draw shield shape
    $points = [System.Drawing.Point[]]@(
        (New-Object System.Drawing.Point(8, 1)),
        (New-Object System.Drawing.Point(14, 3)),
        (New-Object System.Drawing.Point(14, 8)),
        (New-Object System.Drawing.Point(8, 14)),
        (New-Object System.Drawing.Point(2, 8)),
        (New-Object System.Drawing.Point(2, 3))
    )
    $gfx.FillPolygon($brush, $points)

    if ($Paused) {
        # Draw pause bars
        $gfx.DrawLine($pen, 6, 5, 6, 10)
        $gfx.DrawLine($pen, 10, 5, 10, 10)
    } else {
        # Draw checkmark
        $gfx.DrawLine($pen, 5, 8, 7, 10)
        $gfx.DrawLine($pen, 7, 10, 11, 5)
    }

    $pen.Dispose()
    $brush.Dispose()
    $gfx.Dispose()

    $hIcon = $bmp.GetHicon()
    $icon = [System.Drawing.Icon]::FromHandle($hIcon)
    $cloned = [System.Drawing.Icon]$icon.Clone()
    $bmp.Dispose()
    return $cloned
}

function Start-SoundGuardTrayLoop {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Starts internal UI message loop.')]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [SoundGuard.CoreAudio.AudioGuardEngine]$Engine,
        [Parameter(Mandatory = $true)]
        [System.Collections.IDictionary]$Config,
        [Parameter(Mandatory = $true)]
        [string]$ConfigFilePath,
        [Parameter(Mandatory = $true)]
        [System.Threading.EventWaitHandle]$StopHandle,
        [Parameter(Mandatory = $true)]
        [System.Threading.EventWaitHandle]$PauseHandle,
        [Parameter(Mandatory = $true)]
        [System.Threading.EventWaitHandle]$ResumeHandle
    )

    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing

    $activeIcon = New-TrayIconBitmap -Paused $false
    $pausedIcon = New-TrayIconBitmap -Paused $true

    $notifyIcon = New-Object System.Windows.Forms.NotifyIcon
    $notifyIcon.Icon = $activeIcon
    $notifyIcon.Text = 'Sound Guard - Active'
    $notifyIcon.Visible = $true

    $menu = New-Object System.Windows.Forms.ContextMenuStrip

    $script:TrayCtx = @{
        Engine         = $Engine
        Config         = $Config
        ConfigFilePath = $ConfigFilePath
        StopHandle     = $StopHandle
        PauseHandle    = $PauseHandle
        ResumeHandle   = $ResumeHandle
        NotifyIcon     = $notifyIcon
        ActiveIcon     = $activeIcon
        PausedIcon     = $pausedIcon
    }

    $statusItem = New-Object System.Windows.Forms.ToolStripMenuItem
    $statusItem.Text = 'Sound Guard - Active'
    $statusItem.Enabled = $false
    [void]$menu.Items.Add($statusItem)

    $micItem = New-Object System.Windows.Forms.ToolStripMenuItem
    $micItem.Text = 'Locked Mic: (loading)'
    $micItem.Enabled = $false
    [void]$menu.Items.Add($micItem)

    [void]$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))

    $pause15Item = New-Object System.Windows.Forms.ToolStripMenuItem('Pause for 15 minutes')
    $pause15Item.Add_Click({ $script:TrayCtx.Engine.Pause(15) })
    [void]$menu.Items.Add($pause15Item)

    $pause60Item = New-Object System.Windows.Forms.ToolStripMenuItem('Pause for 1 hour')
    $pause60Item.Add_Click({ $script:TrayCtx.Engine.Pause(60) })
    [void]$menu.Items.Add($pause60Item)

    $pauseIndefItem = New-Object System.Windows.Forms.ToolStripMenuItem('Pause indefinitely')
    $pauseIndefItem.Add_Click({ $script:TrayCtx.Engine.Pause(0) })
    [void]$menu.Items.Add($pauseIndefItem)

    $resumeItem = New-Object System.Windows.Forms.ToolStripMenuItem('Resume Guard')
    $resumeItem.Add_Click({ $script:TrayCtx.Engine.Resume() })
    [void]$menu.Items.Add($resumeItem)

    [void]$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))

    $guardMicToggle = New-Object System.Windows.Forms.ToolStripMenuItem('Guard Microphones')
    $guardMicToggle.CheckOnClick = $true
    $guardMicToggle.Checked = $Engine.GuardCapture
    $guardMicToggle.Add_Click({
        $script:TrayCtx.Engine.GuardCapture = $script:TrayCtx.GuardMicToggle.Checked
        $script:TrayCtx.Config.guardCapture = $script:TrayCtx.GuardMicToggle.Checked
        Save-SoundGuardConfig -Path $script:TrayCtx.ConfigFilePath -Config $script:TrayCtx.Config
    })
    [void]$menu.Items.Add($guardMicToggle)

    $guardOutToggle = New-Object System.Windows.Forms.ToolStripMenuItem('Guard Speakers / Headphones')
    $guardOutToggle.CheckOnClick = $true
    $guardOutToggle.Checked = $Engine.GuardPlayback
    $guardOutToggle.Add_Click({
        $script:TrayCtx.Engine.GuardPlayback = $script:TrayCtx.GuardOutToggle.Checked
        $script:TrayCtx.Config.guardPlayback = $script:TrayCtx.GuardOutToggle.Checked
        Save-SoundGuardConfig -Path $script:TrayCtx.ConfigFilePath -Config $script:TrayCtx.Config
    })
    [void]$menu.Items.Add($guardOutToggle)

    [void]$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))

    $openLogItem = New-Object System.Windows.Forms.ToolStripMenuItem('Open Log File')
    $openLogItem.Add_Click({
        if (Test-Path -LiteralPath $script:LogPath) {
            Start-Process -FilePath 'notepad.exe' -ArgumentList $script:LogPath
        }
    })
    [void]$menu.Items.Add($openLogItem)

    $openFolderItem = New-Object System.Windows.Forms.ToolStripMenuItem('Open Sound Guard Folder')
    $openFolderItem.Add_Click({
        Start-Process -FilePath 'explorer.exe' -ArgumentList $script:AppDataDir
    })
    [void]$menu.Items.Add($openFolderItem)

    [void]$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))

    $exitItem = New-Object System.Windows.Forms.ToolStripMenuItem('Exit Sound Guard')
    $exitItem.Add_Click({
        [System.Windows.Forms.Application]::ExitThread()
    })
    [void]$menu.Items.Add($exitItem)

    $script:TrayCtx.StatusItem = $statusItem
    $script:TrayCtx.MicItem = $micItem
    $script:TrayCtx.ResumeItem = $resumeItem
    $script:TrayCtx.Pause15Item = $pause15Item
    $script:TrayCtx.Pause60Item = $pause60Item
    $script:TrayCtx.PauseIndefItem = $pauseIndefItem
    $script:TrayCtx.GuardMicToggle = $guardMicToggle
    $script:TrayCtx.GuardOutToggle = $guardOutToggle

    $notifyIcon.ContextMenuStrip = $menu

    $script:TrayCtx.UpdateUi = {
        $ctx = $script:TrayCtx
        $isPaused = $ctx.Engine.IsPaused
        $ctx.NotifyIcon.Icon = if ($isPaused) { $ctx.PausedIcon } else { $ctx.ActiveIcon }
        $ctx.StatusItem.Text = if ($isPaused) { 'Sound Guard - Paused' } else { 'Sound Guard - Active' }
        $lockedMic = $ctx.Engine.GetLockedCaptureName()
        if ($lockedMic.Length -gt 42) {
            $lockedMic = $lockedMic.Substring(0, 39) + '...'
        }
        $ctx.MicItem.Text = 'Locked Mic: ' + $lockedMic
        $ctx.ResumeItem.Visible = $isPaused
        $ctx.Pause15Item.Visible = -not $isPaused
        $ctx.Pause60Item.Visible = -not $isPaused
        $ctx.PauseIndefItem.Visible = -not $isPaused

        $tip = if ($isPaused) {
            'Sound Guard (Paused)'
        } else {
            'Sound Guard - ' + $lockedMic
        }
        if ($tip.Length -gt 63) {
            $tip = $tip.Substring(0, 60) + '...'
        }
        $ctx.NotifyIcon.Text = $tip
    }

    $menu.Add_Opening({ & $script:TrayCtx.UpdateUi })
    & $script:TrayCtx.UpdateUi

    $ipcTimer = New-Object System.Windows.Forms.Timer
    $ipcTimer.Interval = 500
    $ipcTimer.Add_Tick({
        $ctx = $script:TrayCtx
        if ($ctx.StopHandle.WaitOne(0)) {
            [System.Windows.Forms.Application]::ExitThread()
            return
        }
        if ($ctx.PauseHandle.WaitOne(0)) {
            $ctx.Engine.Pause(0)
            & $ctx.UpdateUi
        }
        if ($ctx.ResumeHandle.WaitOne(0)) {
            $ctx.Engine.Resume()
            & $ctx.UpdateUi
        }
    })
    $ipcTimer.Start()

    try {
        [System.Windows.Forms.Application]::Run()
    } finally {
        $ipcTimer.Stop()
        $ipcTimer.Dispose()
        $notifyIcon.Visible = $false
        $notifyIcon.Dispose()
        $menu.Dispose()
        $activeIcon.Dispose()
        $pausedIcon.Dispose()
    }
}

# ==============================================================================
# Command dispatch
# ==============================================================================

if ($Version) {
    Write-Output ('Sound Guard v{0}' -f $script:AppVersion)
    exit 0
}

if ($List) {
    Show-AudioDeviceList
    exit 0
}

if ($Status) {
    Show-SoundGuardStatus
    exit 0
}

if ($Stop) {
    Stop-SoundGuardInstance
    exit 0
}

if ($Pause) {
    if (Send-SoundGuardSignal -EventName $script:PauseEventName) {
        Write-Output 'Pause signal sent to Sound Guard.'
    } else {
        Write-Output 'Sound Guard is not currently running.'
    }
    exit 0
}

if ($Resume) {
    if (Send-SoundGuardSignal -EventName $script:ResumeEventName) {
        Write-Output 'Resume signal sent to Sound Guard.'
    } else {
        Write-Output 'Sound Guard is not currently running.'
    }
    exit 0
}

if ($InstallTask) {
    Register-SoundGuardTask
    exit 0
}

if ($UninstallTask) {
    Unregister-SoundGuardTask
    exit 0
}

if ($QuickInstall) {
    Invoke-QuickInstall
    exit 0
}

if ($SetupInstall) {
    Invoke-SetupInstall
    exit 0
}

# ==============================================================================
# Main background guard runtime
# ==============================================================================

Initialize-AppDirectory

$createdNew = $false
$mutex = New-Object System.Threading.Mutex($true, $script:MutexName, [ref]$createdNew)
if (-not $createdNew) {
    $mutex.Dispose()
    exit 0
}

$stopHandle = New-Object System.Threading.EventWaitHandle($false, [System.Threading.EventResetMode]::AutoReset, $script:StopEventName)
$pauseHandle = New-Object System.Threading.EventWaitHandle($false, [System.Threading.EventResetMode]::AutoReset, $script:PauseEventName)
$resumeHandle = New-Object System.Threading.EventWaitHandle($false, [System.Threading.EventResetMode]::AutoReset, $script:ResumeEventName)
$engine = $null

try {
    $config = Read-SoundGuardConfig -Path $ConfigPath
    if ($PSBoundParameters.ContainsKey('PreferredMic')) {
        $config.preferredMic = $PreferredMic
    }
    if ($PSBoundParameters.ContainsKey('PreferredSpeaker')) {
        $config.preferredSpeaker = $PreferredSpeaker
    }
    if ($ArrivalGraceSeconds -ge 3) {
        $config.arrivalGraceSeconds = $ArrivalGraceSeconds
    }

    Add-CoreAudioType

    $engine = New-Object SoundGuard.CoreAudio.AudioGuardEngine(
        [bool]$config.guardCapture,
        [bool]$config.guardPlayback,
        [string]$config.preferredMic,
        [string]$config.preferredSpeaker,
        [int]$config.arrivalGraceSeconds,
        $script:LogPath,
        $script:StatePath,
        $script:AppVersion,
        $PID
    )
    $engine.Start()

    $useTray = (-not $NoTray) -and [bool]$config.showTrayIcon -and [System.Environment]::UserInteractive
    if ($useTray) {
        Start-SoundGuardTrayLoop `
            -Engine $engine `
            -Config $config `
            -ConfigFilePath $ConfigPath `
            -StopHandle $stopHandle `
            -PauseHandle $pauseHandle `
            -ResumeHandle $resumeHandle
    } else {
        $waitHandles = [System.Threading.WaitHandle[]]@($stopHandle, $pauseHandle, $resumeHandle)
        while ($true) {
            $idx = [System.Threading.WaitHandle]::WaitAny($waitHandles)
            if ($idx -eq 0) {
                break
            } elseif ($idx -eq 1) {
                $engine.Pause($PauseMinutes)
            } elseif ($idx -eq 2) {
                $engine.Resume()
            }
        }
    }
} finally {
    if ($null -ne $engine) {
        $engine.Dispose()
    }
    $stopHandle.Dispose()
    $pauseHandle.Dispose()
    $resumeHandle.Dispose()
    try {
        $mutex.ReleaseMutex()
    } catch {
        Write-Verbose ('Mutex release skipped: {0}' -f $_.Exception.Message)
    }
    $mutex.Dispose()
}
