@echo off
setlocal

set "PS_SCRIPT=%LOCALAPPDATA%\SoundGuard\sound_guard.ps1"
if not exist "%PS_SCRIPT%" set "PS_SCRIPT=%~dp0sound_guard.ps1"

if not exist "%PS_SCRIPT%" (
    echo ERROR: sound_guard.ps1 not found. Run install_startup.bat first.
    pause
    exit /b 1
)

powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%PS_SCRIPT%" -Stop
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%PS_SCRIPT%" -Configure
if errorlevel 1 (
    echo ERROR: Configuration failed.
    pause
    exit /b 1
)

echo.
echo Restarting Sound Guard with your new settings...
start "" powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "%PS_SCRIPT%"
timeout /t 2 /nobreak >nul

echo.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%PS_SCRIPT%" -Status
pause
