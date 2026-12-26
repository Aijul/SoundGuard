@echo off
setlocal

set "PS_SCRIPT=%~dp0sound_guard.ps1"
if not exist "%PS_SCRIPT%" set "PS_SCRIPT=%LOCALAPPDATA%\SoundGuard\sound_guard.ps1"

if not exist "%PS_SCRIPT%" (
    echo ERROR: sound_guard.ps1 not found.
    pause
    exit /b 1
)

if /i "%~1"=="--configure" (
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%PS_SCRIPT%" -Configure
    exit /b %ERRORLEVEL%
)

if /i "%~1"=="--status" (
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%PS_SCRIPT%" -Status
    exit /b %ERRORLEVEL%
)

if /i "%~1"=="--stop" (
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%PS_SCRIPT%" -Stop
    exit /b %ERRORLEVEL%
)

if /i "%~1"=="--debug" (
    echo Starting Sound Guard in foreground debug mode. Press Ctrl+C to stop.
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%PS_SCRIPT%" -DebugLog
    exit /b %ERRORLEVEL%
)

start "" powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "%PS_SCRIPT%"
exit /b 0
