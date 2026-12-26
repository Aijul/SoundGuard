@echo off
setlocal

rem ============================================================================
rem Sound Guard - Stops Windows from automatically switching your default
rem audio input whenever a USB device (new or previously used) is plugged in.
rem ============================================================================
rem Optional: Set part of your preferred mic's name (e.g. HyperX, Yeti, Realtek).
rem Leave blank for zero-config auto-guard: protects your current input from
rem newly plugged-in devices while still allowing manual switches in Settings.
set "SG_PREFERRED_MIC="

rem How often (in seconds) to check for newly plugged-in input devices
set "SG_POLL_SECONDS=1"

rem Seconds after a USB audio device arrives during which Windows auto-switches
rem to it will be blocked and reverted to your previous input device
set "SG_ARRIVAL_GRACE_SECONDS=15"

set "SG_SCRIPT_PATH=%~f0"

if /i "%~1"=="--setup" (
    echo Checking/installing PowerShell module AudioDeviceCmdlets...
    powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12; if (-not (Get-Module -ListAvailable -Name AudioDeviceCmdlets)) { Install-PackageProvider -Name NuGet -MinimumVersion 2.8.5.201 -Scope CurrentUser -Force | Out-Null; Install-Module -Name AudioDeviceCmdlets -Scope CurrentUser -Force -AllowClobber }; Write-Host 'AudioDeviceCmdlets is ready.' -ForegroundColor Green"
    exit /b %ERRORLEVEL%
)

if /i "%~1"=="--stop" (
    powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "$tag = 'SOUNDGUARD_' + 'PS__'; Get-CimInstance Win32_Process -Filter 'Name=''powershell.exe''' | Where-Object { $_.ProcessId -ne $PID -and $_.CommandLine -like ('*' + $tag + '*') } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }"
    exit /b 0
)

start "" powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -Command "$m = '#__' + 'SOUNDGUARD_PS__'; $parts = (Get-Content -LiteralPath $env:SG_SCRIPT_PATH -Raw).Split([string[]]@($m), 2, [System.StringSplitOptions]::None); if ($parts.Length -eq 2) { Invoke-Expression $parts[1] }"
exit /b 0

#__SOUNDGUARD_PS__
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$createdNew = $false
$mutex = New-Object System.Threading.Mutex($true, 'Local\SoundGuardMutex', [ref]$createdNew)
if (-not $createdNew) {
    exit 0
}

try {
    if (-not (Get-Module -ListAvailable -Name AudioDeviceCmdlets)) {
        Install-PackageProvider -Name NuGet -MinimumVersion 2.8.5.201 -Scope CurrentUser -Force | Out-Null
        Install-Module -Name AudioDeviceCmdlets -Scope CurrentUser -Force -AllowClobber
    }
    Import-Module AudioDeviceCmdlets -ErrorAction Stop

    $preferredMic = $env:SG_PREFERRED_MIC

    $pollSeconds = 1
    if ($env:SG_POLL_SECONDS -as [int]) {
        $pollSeconds = [Math]::Max(1, [int]$env:SG_POLL_SECONDS)
    }

    $arrivalGraceSeconds = 15
    if ($env:SG_ARRIVAL_GRACE_SECONDS -as [int]) {
        $arrivalGraceSeconds = [Math]::Max(3, [int]$env:SG_ARRIVAL_GRACE_SECONDS)
    }

    # Tracks active Recording device IDs -> UTC timestamp when plugged in
    $knownDevices = @{}
    $initialized = $false
    $lockedRecId = $null
    $lockedCommId = $null

    while ($true) {
        try {
            $now = [DateTime]::UtcNow
            $allRec = @(Get-AudioDevice -List -ErrorAction SilentlyContinue | Where-Object { $_.Type -eq 'Recording' })

            $presentIds = @{}
            foreach ($dev in $allRec) {
                $presentIds[$dev.ID] = $true
            }

            # Drop unplugged devices so re-plugging an old USB device is caught as a new arrival
            foreach ($id in @($knownDevices.Keys)) {
                if (-not $presentIds.ContainsKey($id)) {
                    $knownDevices.Remove($id)
                }
            }

            if ($allRec.Count -eq 0) {
                Start-Sleep -Seconds $pollSeconds
                continue
            }

            $currentRec  = $allRec | Where-Object { $_.Default } | Select-Object -First 1
            $currentComm = $allRec | Where-Object { $_.DefaultCommunication } | Select-Object -First 1

            if (-not $initialized) {
                foreach ($dev in $allRec) {
                    $knownDevices[$dev.ID] = [DateTime]::MinValue
                }
                if ($null -ne $currentRec)  { $lockedRecId  = $currentRec.ID }
                if ($null -ne $currentComm) { $lockedCommId = $currentComm.ID }
                $initialized = $true
            } else {
                foreach ($dev in $allRec) {
                    if (-not $knownDevices.ContainsKey($dev.ID)) {
                        $knownDevices[$dev.ID] = $now
                    }
                }
            }

            # Mode 1: Explicit preferred mic (always enforced while connected)
            $enforcedPreferred = $false
            if (-not [string]::IsNullOrWhiteSpace($preferredMic)) {
                $target = $allRec | Where-Object { $_.Name -like "*$preferredMic*" } | Select-Object -First 1
                if ($null -ne $target) {
                    $needRec  = ($null -eq $currentRec)  -or ($currentRec.ID  -ne $target.ID)
                    $needComm = ($null -eq $currentComm) -or ($currentComm.ID -ne $target.ID)

                    if ($needRec -and $needComm) {
                        Set-AudioDevice -ID $target.ID | Out-Null
                    } elseif ($needRec) {
                        Set-AudioDevice -ID $target.ID -DefaultOnly | Out-Null
                    } elseif ($needComm) {
                        Set-AudioDevice -ID $target.ID -CommunicationOnly | Out-Null
                    }

                    $lockedRecId = $target.ID
                    $lockedCommId = $target.ID
                    $enforcedPreferred = $true
                }
            }

            # Mode 2: Smart auto-guard (blocks Windows auto-switching on any USB plug-in)
            if (-not $enforcedPreferred) {
                $restoreRec = $false
                if ($null -ne $currentRec) {
                    if ($null -eq $lockedRecId -or -not $presentIds.ContainsKey($lockedRecId)) {
                        $lockedRecId = $currentRec.ID
                    } elseif ($currentRec.ID -ne $lockedRecId) {
                        $arrivedAt = $knownDevices[$currentRec.ID]
                        $isNewArrival = ($null -ne $arrivedAt) -and (($now - $arrivedAt).TotalSeconds -le $arrivalGraceSeconds)
                        if ($isNewArrival) {
                            $restoreRec = $true
                        } else {
                            $lockedRecId = $currentRec.ID
                        }
                    }
                }

                $restoreComm = $false
                if ($null -ne $currentComm) {
                    if ($null -eq $lockedCommId -or -not $presentIds.ContainsKey($lockedCommId)) {
                        $lockedCommId = $currentComm.ID
                    } elseif ($currentComm.ID -ne $lockedCommId) {
                        $arrivedAt = $knownDevices[$currentComm.ID]
                        $isNewArrival = ($null -ne $arrivedAt) -and (($now - $arrivedAt).TotalSeconds -le $arrivalGraceSeconds)
                        if ($isNewArrival) {
                            $restoreComm = $true
                        } else {
                            $lockedCommId = $currentComm.ID
                        }
                    }
                }

                if ($restoreRec -and $restoreComm -and ($lockedRecId -eq $lockedCommId)) {
                    Set-AudioDevice -ID $lockedRecId | Out-Null
                } else {
                    if ($restoreRec) {
                        Set-AudioDevice -ID $lockedRecId -DefaultOnly | Out-Null
                    }
                    if ($restoreComm) {
                        Set-AudioDevice -ID $lockedCommId -CommunicationOnly | Out-Null
                    }
                }
            }
        } catch {
            # Ignore transient errors while USB audio endpoints initialize
        }

        Start-Sleep -Seconds $pollSeconds
    }
} finally {
    $mutex.ReleaseMutex()
    $mutex.Dispose()
}
