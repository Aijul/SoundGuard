@echo off
setlocal

set "PS_SCRIPT=%LOCALAPPDATA%\SoundGuard\sound_guard.ps1"
if not exist "%PS_SCRIPT%" set "PS_SCRIPT=%~dp0sound_guard.ps1"

if not exist "%PS_SCRIPT%" (
    echo Sound Guard is not installed.
    pause
    exit /b 1
)

powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%PS_SCRIPT%" -Status
echo.
pause
