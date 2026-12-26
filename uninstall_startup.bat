@echo off
setlocal

set "SOURCE=%~dp0sound_guard.bat"
set "STARTUP_DIR=%APPDATA%\Microsoft\Windows\Start Menu\Programs\Startup"
set "TARGET=%STARTUP_DIR%\sound_guard.bat"

echo Stopping Sound Guard...
if exist "%SOURCE%" (
    call "%SOURCE%" --stop
) else if exist "%TARGET%" (
    call "%TARGET%" --stop
) else (
    powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "$tag = 'SOUNDGUARD_' + 'PS__'; Get-CimInstance Win32_Process -Filter 'Name=''powershell.exe''' | Where-Object { $_.ProcessId -ne $PID -and $_.CommandLine -like ('*' + $tag + '*') } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }"
)

if exist "%TARGET%" (
    del /f /q "%TARGET%"
    echo Removed from Windows Startup:
    echo   %TARGET%
) else (
    echo Sound Guard was not found in Windows Startup.
)

echo Done!
pause
