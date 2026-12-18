@echo off
setlocal
title Rebar - Series S (Keyboard + Mouse)
set "REBAR_ROOT=%~dp0"
if "%REBAR_ROOT:~-1%"=="\" set "REBAR_ROOT=%REBAR_ROOT:~0,-1%"

if not exist "%REBAR_ROOT%\game-dir.txt" (
    echo ERROR: game-dir.txt not found!
    echo Please run 1-Select-Game-Folder.bat first to choose your game folder.
    pause
    exit /b 1
)

rem game-dir.txt is UTF-8 (written by 1-Select-Game-Folder.bat): read it with code page 65001, then restore.
set "REBAR_OLD_CP="
for /f "tokens=2 delims=:." %%c in ('chcp') do set /a "REBAR_OLD_CP=%%c"
chcp 65001 >nul
set /p "REBAR_GAME_DIR="<"%REBAR_ROOT%\game-dir.txt"
if defined REBAR_OLD_CP chcp %REBAR_OLD_CP% >nul
set "REBAR_GAME_DIR=%REBAR_GAME_DIR:"=%"
if "%REBAR_GAME_DIR:~-1%"=="\" set "REBAR_GAME_DIR=%REBAR_GAME_DIR:~0,-1%"
set "REBAR_GAME_EXE=%REBAR_GAME_DIR%\game_scarlett_master.exe"
if exist "%REBAR_GAME_EXE%" goto :rebar_dir_ok
rem A hand-made game-dir.txt is written in the system code page, not UTF-8: re-read it there.
for /f "tokens=3" %%a in ('reg query "HKLM\SYSTEM\CurrentControlSet\Control\Nls\CodePage" /v ACP 2^>nul') do set "REBAR_ANSI_CP=%%a"
set "REBAR_GAME_DIR="
if defined REBAR_ANSI_CP chcp %REBAR_ANSI_CP% >nul
set /p "REBAR_GAME_DIR="<"%REBAR_ROOT%\game-dir.txt"
if defined REBAR_OLD_CP chcp %REBAR_OLD_CP% >nul
set "REBAR_GAME_DIR=%REBAR_GAME_DIR:"=%"
if "%REBAR_GAME_DIR:~-1%"=="\" set "REBAR_GAME_DIR=%REBAR_GAME_DIR:~0,-1%"
set "REBAR_GAME_EXE=%REBAR_GAME_DIR%\game_scarlett_master.exe"
:rebar_dir_ok

if not exist "%REBAR_GAME_EXE%" (
    echo ERROR: game_scarlett_master.exe not found at:
    echo   %REBAR_GAME_EXE%
    echo Please re-run 1-Select-Game-Folder.bat and pick the correct folder.
    pause
    exit /b 1
)

if not exist "%REBAR_ROOT%\data" mkdir "%REBAR_ROOT%\data"
if not exist "%REBAR_ROOT%\logs" mkdir "%REBAR_ROOT%\logs"
if not exist "%REBAR_ROOT%\mods" mkdir "%REBAR_ROOT%\mods"

if not defined REBAR_DATA_DIR set "REBAR_DATA_DIR=%REBAR_ROOT%\data"
set "REBAR_DLSS_PATH=%REBAR_ROOT%\bin\dlss"
set "REBAR_FSR_PATH=%REBAR_ROOT%\bin\fsr"
set "REBAR_SHADER_REPLACE=%REBAR_ROOT%\bin\shader-replace"
set "REBAR_CONTROLS=mnk"
set "REBAR_CONTROLS_INI=%REBAR_ROOT%\controls.ini"
set "REBAR_PROMPTS=keys"
set "REBAR_MOUSE_CAMERA=direct"
set "REBAR_KEYBOARD_DRIVING=1"
set "REBAR_VEHICLE_AUTO_CENTER=0"
set "REBAR_DISPLAY_MODE=borderless"
set "REBAR_PRELOAD_THREADS=high"

echo Starting Rebar (Series S, Keyboard + Mouse)...
echo Game:     %REBAR_GAME_DIR%
echo Mode:     Keyboard + Mouse (PC key prompts, direct 1:1 mouse, keyboard driving)
echo Data:     %REBAR_DATA_DIR%
if defined REBAR_CACHE_DIR goto :rebar_show_cache
echo Cache:    resolved by rebar.exe; see logs\play.log
goto :rebar_cache_shown
:rebar_show_cache
echo Cache:    %REBAR_CACHE_DIR%
:rebar_cache_shown
echo In-game:  F10 = Settings, F9 = Overlay, F7 = 1st-Person, Alt+Enter = Fullscreen
echo.

pushd "%REBAR_ROOT%"
powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "$log = Join-Path (Join-Path $env:REBAR_ROOT 'logs') ('rebar-seriess-kbm-{0:yyyyMMdd-HHmmss}.log' -f (Get-Date)); Write-Host ('Log: ' + $log); & (Join-Path $env:REBAR_ROOT 'bin\rebar.exe') run $env:REBAR_GAME_EXE --console series-s --execute 2>&1 | ForEach-Object { $_.ToString() } | Tee-Object -LiteralPath $log; exit $LASTEXITCODE"
set "RC=%ERRORLEVEL%"
popd
if not "%RC%"=="0" (
    echo.
    echo Rebar ended with code %RC%. Check the logs folder for details:
    echo Logs are in: %REBAR_ROOT%\logs
    pause
)
exit /b %RC%
