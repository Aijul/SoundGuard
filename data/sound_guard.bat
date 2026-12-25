@echo off
setlocal

set "PS_SCRIPT=%~dp0SoundGuard.ps1"

if not exist "%PS_SCRIPT%" (
    echo ERROR: SoundGuard.ps1 was not found in "%~dp0".
    exit /b 1
)

if /i "%~1"=="--status" (
    powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "%PS_SCRIPT%" -Status
    exit /b %ERRORLEVEL%
)

if /i "%~1"=="--list" (
    powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "%PS_SCRIPT%" -List
    exit /b %ERRORLEVEL%
)

if /i "%~1"=="--stop" (
    powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "%PS_SCRIPT%" -Stop
    exit /b %ERRORLEVEL%
)

if /i "%~1"=="--pause" (
    powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "%PS_SCRIPT%" -Pause
    exit /b %ERRORLEVEL%
)

if /i "%~1"=="--resume" (
    powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "%PS_SCRIPT%" -Resume
    exit /b %ERRORLEVEL%
)

if /i "%~1"=="--version" (
    powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "%PS_SCRIPT%" -Version
    exit /b %ERRORLEVEL%
)

if /i "%~1"=="--no-tray" (
    start "" powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy RemoteSigned -File "%PS_SCRIPT%" -NoTray
    exit /b 0
)

if /i "%~1"=="--help" goto :usage
if /i "%~1"=="-h" goto :usage

if "%~1"=="" (
    start "" powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy RemoteSigned -File "%PS_SCRIPT%"
    exit /b 0
)

powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "%PS_SCRIPT%" %*
exit /b %ERRORLEVEL%

:usage
echo Sound Guard - Usage:
echo   sound_guard.bat             Start Sound Guard with system tray icon
echo   sound_guard.bat --no-tray   Start Sound Guard without system tray icon
echo   sound_guard.bat --status    Show running status and locked devices
echo   sound_guard.bat --list      List active Windows audio devices
echo   sound_guard.bat --pause     Pause guarding until resumed
echo   sound_guard.bat --resume    Resume guarding
echo   sound_guard.bat --stop      Stop the running Sound Guard instance
echo   sound_guard.bat --version   Show version
exit /b 0
