@echo off
setlocal
title Sound Guard Setup

set "PS_SCRIPT=%~dp0data\SoundGuard.ps1"

if not exist "%PS_SCRIPT%" (
    echo ERROR: Required file "data\SoundGuard.ps1" was not found.
    echo Make sure you extracted the entire ZIP archive before running Install.bat.
    pause
    exit /b 1
)

rem Unblock script if extracted from a downloaded GitHub ZIP (Mark-of-the-Web)
powershell.exe -NoProfile -Command "Unblock-File -LiteralPath '%PS_SCRIPT%' -ErrorAction SilentlyContinue" >nul 2>&1

:menu
cls
echo ============================================================
echo   Sound Guard v0.4.5
echo   Stop Windows from hijacking your audio devices on USB plug-in
echo ============================================================
echo.
echo   1. Quick Install (recommended)
echo      Protects your current default mic and speakers/headphones
echo      right away and starts automatically at login.
echo.
echo   2. Setup Install (choose devices)
echo      Lists all your microphones and speakers/headphones so you
echo      can pick exact devices (or skip / auto-guard either one).
echo.
echo   3. Uninstall Sound Guard
echo      Stops Sound Guard and removes it from Windows startup.
echo.
echo   0. Exit
echo.
set "CHOICE="
set /p "CHOICE=Choose an option (1, 2, 3, or 0): "

if "%CHOICE%"=="1" goto :quick
if "%CHOICE%"=="2" goto :setup
if "%CHOICE%"=="3" goto :uninstall
if "%CHOICE%"=="0" exit /b 0

echo.
echo Invalid choice. Please enter 1, 2, 3, or 0.
timeout /t 2 /nobreak >nul
goto :menu

:quick
echo.
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "%PS_SCRIPT%" -QuickInstall
if errorlevel 1 goto :unblock_hint
echo.
pause
exit /b 0

:setup
echo.
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "%PS_SCRIPT%" -SetupInstall
if errorlevel 1 goto :unblock_hint
echo.
pause
exit /b 0

:uninstall
echo.
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "%PS_SCRIPT%" -Stop
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "%PS_SCRIPT%" -UninstallTask
echo.
echo Done! Sound Guard has been stopped and removed from Windows startup.
echo Optional: You may also delete "%LOCALAPPDATA%\SoundGuard\" to remove config and logs.
echo.
pause
exit /b 0

:unblock_hint
echo.
echo TIP: If Windows blocked the script because it was downloaded as a ZIP,
echo right-click the ZIP file -^> Properties -^> check "Unblock" -^> OK,
echo then extract again and re-run Install.bat.
echo.
pause
exit /b 1
