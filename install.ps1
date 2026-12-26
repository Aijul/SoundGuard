<#
.SYNOPSIS
    Downloads and installs (or uninstalls) Sound Guard for Windows 10 / 11.

.DESCRIPTION
    Fetches SoundGuard.ps1 and sound_guard.bat directly from the official
    Aijul/SoundGuard GitHub repository into %LOCALAPPDATA%\SoundGuard\,
    validates PowerShell syntax before installing, and runs Sound Guard's
    built-in Quick Install, Setup Install, or Uninstall flow.

.EXAMPLE
    irm https://raw.githubusercontent.com/Aijul/SoundGuard/main/install.ps1 | iex
    Downloads Sound Guard and runs Quick Install.

.EXAMPLE
    & ([scriptblock]::Create((irm https://raw.githubusercontent.com/Aijul/SoundGuard/main/install.ps1))) -Setup
    Downloads Sound Guard and runs interactive Setup Install to pick devices.

.EXAMPLE
    & ([scriptblock]::Create((irm https://raw.githubusercontent.com/Aijul/SoundGuard/main/install.ps1))) -Uninstall
    Stops Sound Guard, removes it from Windows startup, and removes installed scripts.

.EXAMPLE
    & ([scriptblock]::Create((irm https://raw.githubusercontent.com/Aijul/SoundGuard/main/install.ps1))) -Uninstall -Purge
    Uninstalls Sound Guard and deletes %LOCALAPPDATA%\SoundGuard\ (config and logs).
#>
[CmdletBinding()]
param(
    [switch]$Setup,
    [switch]$Uninstall,
    [switch]$Purge,
    [string]$Version = 'main'
)

# Run inside a child scriptblock so strict mode, preferences, and variables
# never leak into the caller's interactive session when invoked via `irm ... | iex`.
& {
    param(
        [bool]$UseSetup,
        [bool]$DoUninstall,
        [bool]$DoPurge,
        [string]$GitRef
    )

    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'
    $ProgressPreference = 'SilentlyContinue'

    if ([System.Environment]::OSVersion.Platform -ne [System.PlatformID]::Win32NT) {
        throw 'Sound Guard is a Windows 10/11 utility and can only be installed on Windows.'
    }

    if ([string]::IsNullOrWhiteSpace($env:LOCALAPPDATA)) {
        throw 'LOCALAPPDATA environment variable is not set.'
    }

    $taskName = 'SoundGuard'
    $installDir = Join-Path -Path $env:LOCALAPPDATA -ChildPath 'SoundGuard'
    $installedScript = Join-Path -Path $installDir -ChildPath 'SoundGuard.ps1'
    $installedCli = Join-Path -Path $installDir -ChildPath 'sound_guard.bat'

    if ($DoUninstall) {
        Write-Output 'Uninstalling Sound Guard...'

        $uninstalledViaScript = $false
        if (Test-Path -LiteralPath $installedScript) {
            & powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File $installedScript -Stop
            $stopCode = $LASTEXITCODE
            & powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File $installedScript -UninstallTask
            $taskCode = $LASTEXITCODE
            $uninstalledViaScript = ($stopCode -eq 0 -and $taskCode -eq 0)
        }

        if (-not $uninstalledViaScript) {
            $stopHandle = $null
            try {
                if ([System.Threading.EventWaitHandle]::TryOpenExisting('Local\SoundGuardStopEvent', [ref]$stopHandle)) {
                    [void]$stopHandle.Set()
                    $stopHandle.Dispose()
                    Write-Output 'Stop signal sent to running Sound Guard instance.'
                    Start-Sleep -Seconds 1
                }
            } catch {
                Write-Verbose ('Could not signal running Sound Guard instance: {0}' -f $_.Exception.Message)
            }

            $existingTask = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
            if ($null -ne $existingTask) {
                Unregister-ScheduledTask -TaskName $taskName -Confirm:$false
                Write-Output ('Removed Task Scheduler task "{0}".' -f $taskName)
            } else {
                Write-Output ('Task Scheduler task "{0}" was not installed.' -f $taskName)
            }

            if (-not [string]::IsNullOrWhiteSpace($env:APPDATA)) {
                foreach ($legacyName in @('sound_guard.bat', 'SoundGuard.bat')) {
                    $legacyPath = Join-Path -Path $env:APPDATA -ChildPath ('Microsoft\Windows\Start Menu\Programs\Startup\' + $legacyName)
                    if (Test-Path -LiteralPath $legacyPath) {
                        Remove-Item -LiteralPath $legacyPath -Force -ErrorAction SilentlyContinue
                        Write-Output ('Removed legacy Startup folder script: {0}' -f $legacyPath)
                    }
                }
            }
        }

        foreach ($filePath in @($installedScript, $installedCli)) {
            if (Test-Path -LiteralPath $filePath) {
                Remove-Item -LiteralPath $filePath -Force -ErrorAction SilentlyContinue
            }
        }

        if ($DoPurge -and (Test-Path -LiteralPath $installDir)) {
            Remove-Item -LiteralPath $installDir -Recurse -Force
            Write-Output ('Removed Sound Guard directory: {0}' -f $installDir)
        }

        Write-Output ''
        Write-Output 'Done! Sound Guard has been stopped and removed from Windows startup.'
        if (-not $DoPurge -and (Test-Path -LiteralPath $installDir)) {
            Write-Output ('Optional: Delete "{0}" (or re-run with -Uninstall -Purge) to remove config and logs.' -f $installDir)
        }
        return
    }

    if (
        [string]::IsNullOrWhiteSpace($GitRef) -or
        $GitRef -notmatch '^[A-Za-z0-9._/\-]+$' -or
        $GitRef.Contains('..') -or
        $GitRef.StartsWith('/') -or
        $GitRef.EndsWith('/')
    ) {
        throw ('Invalid Version ref "{0}". Expected a branch, tag, or commit SHA.' -f $GitRef)
    }

    # Ensure TLS 1.2 is enabled for older Windows PowerShell 5.1 sessions.
    try {
        [System.Net.ServicePointManager]::SecurityProtocol = (
            [System.Net.ServicePointManager]::SecurityProtocol -bor [System.Net.SecurityProtocolType]::Tls12
        )
    } catch {
        Write-Verbose ('Could not update TLS SecurityProtocol: {0}' -f $_.Exception.Message)
    }

    $baseUrl = 'https://raw.githubusercontent.com/Aijul/SoundGuard/{0}/data' -f $GitRef
    $scriptUrl = '{0}/SoundGuard.ps1' -f $baseUrl
    $cliUrl = '{0}/sound_guard.bat' -f $baseUrl

    if (-not (Test-Path -LiteralPath $installDir)) {
        New-Item -ItemType Directory -Path $installDir -Force | Out-Null
    }

    $tempScript = Join-Path -Path $installDir -ChildPath 'SoundGuard.ps1.download'
    $tempCli = Join-Path -Path $installDir -ChildPath 'sound_guard.bat.download'

    try {
        Write-Output ('Downloading Sound Guard ({0})...' -f $GitRef)

        Invoke-WebRequest -Uri $scriptUrl -OutFile $tempScript -UseBasicParsing
        Invoke-WebRequest -Uri $cliUrl -OutFile $tempCli -UseBasicParsing

        # Verify SoundGuard.ps1 downloaded cleanly and parses with zero syntax errors
        # before overwriting any existing installation.
        $tokens = $null
        $parseErrors = $null
        [void][System.Management.Automation.Language.Parser]::ParseFile($tempScript, [ref]$tokens, [ref]$parseErrors)
        if ($null -eq $tokens -or $tokens.Count -eq 0 -or ($null -ne $parseErrors -and $parseErrors.Count -gt 0)) {
            throw 'Downloaded SoundGuard.ps1 failed PowerShell syntax validation. Aborting install.'
        }

        Move-Item -LiteralPath $tempScript -Destination $installedScript -Force
        Move-Item -LiteralPath $tempCli -Destination $installedCli -Force

        Unblock-File -LiteralPath $installedScript -ErrorAction SilentlyContinue
        Unblock-File -LiteralPath $installedCli -ErrorAction SilentlyContinue
    } finally {
        foreach ($tmp in @($tempScript, $tempCli)) {
            if (Test-Path -LiteralPath $tmp) {
                Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
            }
        }
    }

    $installFlag = if ($UseSetup) { '-SetupInstall' } else { '-QuickInstall' }
    & powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File $installedScript $installFlag
    if ($LASTEXITCODE -ne 0) {
        throw ('Sound Guard installer exited with code {0}.' -f $LASTEXITCODE)
    }

    Write-Output ''
    Write-Output ('Installed to  : {0}' -f $installDir)
    Write-Output ('CLI helper    : & "{0}" --status' -f $installedCli)
    Write-Output 'Uninstall     : & ([scriptblock]::Create((irm https://raw.githubusercontent.com/Aijul/SoundGuard/main/install.ps1))) -Uninstall'
} -UseSetup $Setup.IsPresent -DoUninstall $Uninstall.IsPresent -DoPurge $Purge.IsPresent -GitRef $Version
