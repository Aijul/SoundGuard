@echo off
setlocal

set "INSTALL_DIR=%LOCALAPPDATA%\SoundGuard"
set "INSTALLED_PS=%INSTALL_DIR%\sound_guard.ps1"
set "SOURCE_PS=%~dp0sound_guard.ps1"
set "STARTUP_DIR=%APPDATA%\Microsoft\Windows\Start Menu\Programs\Startup"
set "STARTUP_BAT=%STARTUP_DIR%\SoundGuard.bat"
set "LEGACY_BAT=%STARTUP_DIR%\sound_guard.bat"

echo Stopping Sound Guard...
if exist "%INSTALLED_PS%" (
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%INSTALLED_PS%" -Stop
) else if exist "%SOURCE_PS%" (
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%SOURCE_PS%" -Stop
)

if exist "%STARTUP_BAT%" (
    del /f /q "%STARTUP_BAT%"
    echo Removed from Windows Startup: %STARTUP_BAT%
)
if exist "%LEGACY_BAT%" (
    del /f /q "%LEGACY_BAT%"
    echo Removed legacy startup entry: %LEGACY_BAT%
)
if exist "%INSTALLED_PS%" (
    del /f /q "%INSTALLED_PS%"
    echo Removed installed script: %INSTALLED_PS%
)

echo.
echo Sound Guard has been stopped and removed from Windows Startup.
echo (Your saved config/log, if any, remain in %INSTALL_DIR% and can be deleted manually.)
pause
