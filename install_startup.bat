@echo off
setlocal

set "SOURCE=%~dp0sound_guard.bat"
set "STARTUP_DIR=%APPDATA%\Microsoft\Windows\Start Menu\Programs\Startup"
set "TARGET=%STARTUP_DIR%\sound_guard.bat"

if not exist "%SOURCE%" (
    echo ERROR: sound_guard.bat must be in the same folder as this installer.
    pause
    exit /b 1
)

echo Stopping any existing Sound Guard instance...
call "%SOURCE%" --stop

call "%SOURCE%" --setup
if errorlevel 1 (
    echo Failed to install AudioDeviceCmdlets. Make sure you have internet access and try again.
    pause
    exit /b 1
)

copy /y "%SOURCE%" "%TARGET%" >nul
if errorlevel 1 (
    echo ERROR: Could not copy script to Startup folder:
    echo %STARTUP_DIR%
    pause
    exit /b 1
)

echo.
echo Installed to Windows Startup:
echo   %TARGET%
echo Starting Sound Guard in the background now...
call "%TARGET%"

echo Done! Sound Guard will start automatically every time you sign in to Windows.
pause
