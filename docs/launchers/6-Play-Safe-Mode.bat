@echo off
setlocal
title Rebar - Safe Mode (Crash Recovery)
set "REBAR_ROOT=%~dp0"
if "%REBAR_ROOT:~-1%"=="\" set "REBAR_ROOT=%REBAR_ROOT:~0,-1%"

if not exist "%REBAR_ROOT%\game-dir.txt" (
    echo ERROR: game-dir.txt not found!
    echo Please run 1-Select-Game-Folder.bat first to choose your game folder.
    pause
    exit /b 1
)

set /p "REBAR_GAME_DIR="<"%REBAR_ROOT%\game-dir.txt"
set "REBAR_GAME_DIR=%REBAR_GAME_DIR:"=%"
if "%REBAR_GAME_DIR:~-1%"=="\" set "REBAR_GAME_DIR=%REBAR_GAME_DIR:~0,-1%"
set "REBAR_GAME_EXE=%REBAR_GAME_DIR%\game_scarlett_master.exe"

if not exist "%REBAR_GAME_EXE%" (
    echo ERROR: game_scarlett_master.exe not found at:
    echo   %REBAR_GAME_EXE%
    echo Please re-run 1-Select-Game-Folder.bat and pick the correct folder.
    pause
    exit /b 1
)

if not exist "%REBAR_ROOT%\data" mkdir "%REBAR_ROOT%\data"
if not exist "%REBAR_ROOT%\logs" mkdir "%REBAR_ROOT%\logs"

if not defined REBAR_DATA_DIR set "REBAR_DATA_DIR=%REBAR_ROOT%\data"
set "REBAR_DLSS_PATH=%REBAR_ROOT%\bin\dlss"
set "REBAR_FSR_PATH=%REBAR_ROOT%\bin\fsr"
set "REBAR_SHADER_REPLACE=%REBAR_ROOT%\bin\shader-replace"
set "REBAR_DISPLAY_MODE=borderless"
set "REBAR_PRELOAD_THREADS=high"

rem Safe Mode suppresses rebar's mod loader and MFG Unlocker loader, not
rem every third-party DLL Windows can load: a winmm.dll proxy beside
rem rebar.exe can still be loaded by NVIDIA's API even with the mod loader
rem off. Remove that file if it is the suspect.
rem rebar also writes a crash marker before it starts the title; a forced
rem termination makes the next start of the same executable try Safe Mode
rem once. An updated executable clears the stale marker.
echo Starting Rebar normally first. If it exits with an error, it is started
echo once more in Safe Mode (no mods, no MFG Unlocker, no frame generation,
echo windowed, a separate pipeline cache, conservative budgets).
echo Game:     %REBAR_GAME_DIR%
echo Data:     %REBAR_DATA_DIR%
if defined REBAR_CACHE_DIR goto :rebar_show_cache
echo Cache:    resolved by rebar.exe; see logs\play.log
goto :rebar_cache_shown
:rebar_show_cache
echo Cache:    %REBAR_CACHE_DIR%
:rebar_cache_shown
echo Logs:     %REBAR_ROOT%\logs
echo.

pushd "%REBAR_ROOT%"
powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "$log = Join-Path (Join-Path $env:REBAR_ROOT 'logs') ('rebar-recovery-first-{0:yyyyMMdd-HHmmss}.log' -f (Get-Date)); Write-Host ('Log: ' + $log); & (Join-Path $env:REBAR_ROOT 'bin\rebar.exe') run $env:REBAR_GAME_EXE --execute 2>&1 | ForEach-Object { $_.ToString() } | Tee-Object -FilePath $log; exit $LASTEXITCODE"
set "RC=%ERRORLEVEL%"
popd

if "%RC%"=="0" goto done

echo.
echo Rebar exited with %RC%. Relaunching once in Safe Mode...
echo Use the SAFE MODE lines at the top of the log for the report.
echo.
set "REBAR_SAFE_MODE=1"
pushd "%REBAR_ROOT%"
powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "$log = Join-Path (Join-Path $env:REBAR_ROOT 'logs') ('rebar-recovery-safe-{0:yyyyMMdd-HHmmss}.log' -f (Get-Date)); Write-Host ('Safe Mode log: ' + $log); & (Join-Path $env:REBAR_ROOT 'bin\rebar.exe') run $env:REBAR_GAME_EXE --execute 2>&1 | ForEach-Object { $_.ToString() } | Tee-Object -FilePath $log; exit $LASTEXITCODE"
set "RC=%ERRORLEVEL%"
popd

if not "%RC%"=="0" (
    echo.
    echo Safe Mode also exited with %RC%.
    echo Logs are in: %REBAR_ROOT%\logs
    echo Report the first SAFE MODE lines and the crash address from:
    echo   %REBAR_DATA_DIR%\7952987A\crashes.log
    echo Logs are in: %REBAR_ROOT%\logs
)

:done
if not "%RC%"=="0" pause
exit /b %RC%
