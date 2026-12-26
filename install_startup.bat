@echo off
setlocal

set "SOURCE_PS=%~dp0sound_guard.ps1"
set "INSTALL_DIR=%LOCALAPPDATA%\SoundGuard"
set "INSTALLED_PS=%INSTALL_DIR%\sound_guard.ps1"
set "STARTUP_DIR=%APPDATA%\Microsoft\Windows\Start Menu\Programs\Startup"
set "STARTUP_BAT=%STARTUP_DIR%\SoundGuard.bat"

if not exist "%SOURCE_PS%" (
    echo ERROR: sound_guard.ps1 must be in the same folder as install_startup.bat.
    pause
    exit /b 1
)

if not exist "%INSTALL_DIR%" mkdir "%INSTALL_DIR%"

echo Stopping any existing Sound Guard instance...
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%SOURCE_PS%" -Stop
if exist "%STARTUP_DIR%\sound_guard.bat" del /f /q "%STARTUP_DIR%\sound_guard.bat" >nul 2>&1

copy /y "%SOURCE_PS%" "%INSTALLED_PS%" >nul
if errorlevel 1 (
    echo ERROR: Could not copy sound_guard.ps1 to:
    echo   %INSTALL_DIR%
    pause
    exit /b 1
)

echo.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%INSTALLED_PS%" -Configure
if errorlevel 1 (
    echo ERROR: Sound Guard setup failed.
    pause
    exit /b 1
)

(
    echo @echo off
    echo start "" powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "%%LOCALAPPDATA%%\SoundGuard\sound_guard.ps1"
) > "%STARTUP_BAT%"

if errorlevel 1 (
    echo ERROR: Could not create Windows Startup launcher:
    echo   %STARTUP_BAT%
    pause
    exit /b 1
)

echo.
echo Starting Sound Guard in the background...
start "" powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "%INSTALLED_PS%"
timeout /t 2 /nobreak >nul

echo.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%INSTALLED_PS%" -Status
echo.
echo Installed to Windows Startup:
echo   %STARTUP_BAT%
echo Done! Sound Guard will start automatically every time you sign in to Windows.
pause
