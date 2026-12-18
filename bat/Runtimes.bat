@echo off
rem ===========================================================================
rem  Runtimes.bat - status and download of the vendor runtimes Rebar can use
rem  (D3D12 Agility SDK, DLSS + frame generation + Streamline, AMD FSR, the
rem  optional MFG unlocker, replacement shaders). It calls
rem    scripts\get\get-runtimes.ps1 -Status -ExeDir <folder of rebar.exe>
rem    scripts\get\get-runtimes.ps1 -Fetch <ids> -ExeDir <folder> [-Force]
rem  through lib\runtimes-run.ps1. The script is looked for in scripts\ beside
rem  this .bat, then ..\scripts\ (source checkout). REBAR_RUNTIMES_SCRIPT
rem  overrides. Called from Rebar.bat (menu key 4) or run on its own.
rem ===========================================================================
setlocal DisableDelayedExpansion
set "RBAT_BATDIR=%~dp0"
set "RBAT_LIB=%~dp0lib"
set "RBAT_PS=powershell.exe -NoProfile -ExecutionPolicy Bypass"
if not defined TEMP set "TEMP=%~dp0"
set "RT_TMP=%TEMP%\rebar-rt-%RANDOM%%RANDOM%"
set "RT_LOC=%RT_TMP%-loc.cmd"
set "RT_STATE=%RT_TMP%-state.cmd"

if not exist "%RBAT_LIB%\runtimes-run.ps1" goto :nolib
call :silent
if defined RBAT_TEST_WHERE where choice
title Rebar - Runtimes

if "%RBAT_FROM_REBAR%"=="1" if defined RBAT_EXEDIR goto :located
%RBAT_PS% -File "%RBAT_LIB%\locate.ps1" -Out "%RT_LOC%" -NoGpu -NoNv <nul
if errorlevel 1 goto :locate_failed
if not exist "%RT_LOC%" goto :locate_failed
call :apply RT_LOC
:located

if not defined RBAT_EXEDIR goto :noexe
if not defined RBAT_RUNTIMES_PS1 goto :noscript

:menu
set "RT_OK=0"
if exist "%RT_STATE%" del "%RT_STATE%" >nul 2>&1
echo.
echo  ====================================================================
echo   Rebar - Runtimes
echo  ====================================================================
call :say "   rebar.exe in : " RBAT_EXEDIR
%RBAT_PS% -File "%RBAT_LIB%\runtimes-run.ps1" -Mode status -Out "%RT_STATE%" <nul
if errorlevel 1 goto :status_failed
if not exist "%RT_STATE%" goto :status_failed
call :apply RT_STATE
set "RT_OK=1"
goto :keys
:status_failed
echo.
echo  The runtime status could not be read (see above). Press R to try again.
:keys
echo    1  Fetch D3D12 Agility SDK
echo    2  Fetch DLSS + frame generation (+ Streamline)
echo    3  Fetch AMD FSR
echo    4  Fetch MFG unlocker (optional)
echo    A  Fetch everything that is missing
echo    R  Refresh the status
echo    F  Force a re-fetch of one runtime (asks first)
echo    Q  Quit
echo.
echo  A row that is OK or NOTNEEDED is never downloaded again unless you force it.
echo.
choice /c 1234ARFQ /n /m "Your choice: "
if errorlevel 255 goto :quit
if errorlevel 8 goto :quit
if errorlevel 7 goto :force
if errorlevel 6 goto :menu
if errorlevel 5 goto :all
if errorlevel 4 goto :k4
if errorlevel 3 goto :k3
if errorlevel 2 goto :k2
if errorlevel 1 goto :k1
goto :quit

:k1
set "RT_ID=d3d12"
set "RT_ST=%RT_d3d12%"
goto :decide
:k2
set "RT_ID=dlss"
call :combine_dlss
goto :decide
:k3
set "RT_ID=fsr"
set "RT_ST=%RT_fsr%"
goto :decide
:k4
set "RT_ID=mfg"
set "RT_ST=%RT_mfg%"
goto :decide

:decide
if not "%RT_OK%"=="1" goto :nostatus
if /i "%RT_ST%"=="OK" goto :already
if /i "%RT_ST%"=="NOTNEEDED" goto :notneeded
call :fetch "%RT_ID%" ""
goto :menu

:already
echo.
echo  Already supplied (state OK): nothing to download. Press F to force a re-fetch.
call :pause
goto :menu

:notneeded
echo.
echo  Not needed on this PC (state NOTNEEDED): nothing to download.
echo  Press F if you want it anyway.
call :pause
goto :menu

:nostatus
echo.
echo  The status is not known, so nothing is downloaded. Press R to refresh.
call :pause
goto :menu

:all
if not "%RT_OK%"=="1" goto :nostatus
set "RT_LIST="
call :addmissing d3d12 "%RT_d3d12%"
call :combine_dlss
call :addmissing dlss "%RT_ST%"
call :addmissing fsr "%RT_fsr%"
if /i "%RT_mfg%"=="OK" goto :all_go
if /i "%RT_mfg%"=="NOTNEEDED" goto :all_go
echo.
echo  The MFG unlocker is optional.
choice /c YN /n /m "Fetch it too? [Y/N] "
if errorlevel 255 goto :all_go
if errorlevel 2 goto :all_go
call :addmissing mfg "%RT_mfg%"
:all_go
if not defined RT_LIST goto :all_none
call :fetch "%RT_LIST:~1%" ""
goto :menu
:all_none
echo.
echo  Everything that is needed is already supplied (or not needed).
call :pause
goto :menu

:force
if not "%RT_OK%"=="1" goto :nostatus
echo.
choice /c 1234 /n /m "Force a re-fetch of which runtime? [1-4] "
if errorlevel 255 goto :menu
set "RT_ID=mfg"
if errorlevel 4 goto :force_confirm
set "RT_ID=fsr"
if errorlevel 3 goto :force_confirm
set "RT_ID=dlss"
if errorlevel 2 goto :force_confirm
set "RT_ID=d3d12"
:force_confirm
call :say "  This downloads and replaces: " RT_ID
choice /c YN /n /m "Are you sure? [Y/N] "
if errorlevel 255 goto :menu
if errorlevel 2 goto :menu
call :fetch "%RT_ID%" "-Force"
goto :menu

rem ---------------------------------------------------------------------------
rem  :combine_dlss - DLSS and Streamline are one download (menu key 2)
:combine_dlss
set "RT_ST=MISSING"
set "RT_A=%RT_dlss%"
set "RT_B=%RT_streamline%"
if /i "%RT_A%"=="NOTNEEDED" if /i "%RT_B%"=="NOTNEEDED" set "RT_ST=NOTNEEDED"
if /i "%RT_A%"=="OK" if /i "%RT_B%"=="OK" set "RT_ST=OK"
if /i "%RT_A%"=="OK" if /i "%RT_B%"=="NOTNEEDED" set "RT_ST=OK"
if /i "%RT_A%"=="NOTNEEDED" if /i "%RT_B%"=="OK" set "RT_ST=OK"
exit /b 0

rem  :addmissing id state - append ,id to RT_LIST unless OK / NOTNEEDED
:addmissing
if /i "%~2"=="OK" exit /b 0
if /i "%~2"=="NOTNEEDED" exit /b 0
set "RT_LIST=%RT_LIST%,%~1"
exit /b 0

rem  :fetch ids [-Force]
:fetch
echo.
if "%~2"=="" (%RBAT_PS% -File "%RBAT_LIB%\runtimes-run.ps1" -Mode fetch -Ids %~1 <nul) else %RBAT_PS% -File "%RBAT_LIB%\runtimes-run.ps1" -Mode fetch -Ids %~1 -Force <nul
set "RT_RC=%ERRORLEVEL%"
echo.
if "%RT_RC%"=="0" echo  Fetch finished.
if not "%RT_RC%"=="0" echo  Fetch ended with exit code %RT_RC% (explained above).
call :pause
exit /b %RT_RC%

rem ---------------------------------------------------------------------------
:quit
del "%RT_LOC%" "%RT_STATE%" >nul 2>&1
endlocal
exit /b 0

:nolib
echo.
echo  ERROR: the helper folder "lib" was not found next to Runtimes.bat:
call :say "    " RBAT_LIB
echo.
pause
exit /b 9

:locate_failed
echo.
echo  ERROR: the PowerShell helper lib\locate.ps1 did not run (Windows PowerShell 5.1 is required).
call :pause
endlocal
exit /b 1

:noexe
echo.
echo  ERROR: rebar.exe was not found, so the runtimes folder is not known.
echo  Put this .bat beside rebar.exe (or bin\rebar.exe), or set REBAR_EXE.
call :pause
endlocal
exit /b 1

:noscript
echo.
echo  ERROR: scripts\get\get-runtimes.ps1 was not found.
echo  Looked in scripts\ beside this .bat and in ..\scripts\. Set
echo  REBAR_RUNTIMES_SCRIPT to the full path of get-runtimes.ps1 to use another.
call :pause
endlocal
exit /b 1

:say
setlocal EnableDelayedExpansion
echo(%~1!%~2!
endlocal & exit /b 0

:pause
if defined RBAT_NOPAUSE exit /b 0
pause
exit /b 0

rem  :silent - build (once) and prefer the silent choice.exe: no beeps (lib\silent-choice.ps1)
:silent
if "%RBAT_SILENT_ON%"=="1" exit /b 0
if not exist "%RBAT_LIB%\silent-choice.ps1" exit /b 0
%RBAT_PS% -File "%RBAT_LIB%\silent-choice.ps1" <nul
if errorlevel 1 exit /b 0
set "RBAT_SD=%LOCALAPPDATA%\rebar\silent"
if defined RBAT_SILENT_DIR set "RBAT_SD=%RBAT_SILENT_DIR%"
if not exist "%RBAT_SD%\choice.exe" exit /b 0
set "PATH=%RBAT_SD%;%PATH%"
set "RBAT_SILENT_ON=1"
exit /b 0

:apply
set "RT_CP="
for /f "tokens=2 delims=:." %%C in ('chcp ^<nul') do set "RT_CP=%%C"
chcp 65001 <nul >nul 2>&1
call "%%%~1%%"
if defined RT_CP chcp %RT_CP% <nul >nul 2>&1
set "RT_CP="
exit /b 0
