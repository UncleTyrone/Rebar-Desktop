@echo off
rem ===========================================================================
rem  Rebar.bat - one launcher for everything the numbered .bat files did:
rem    1  select the game folder          (was 1-Select-Game-Folder.bat)
rem    2  NVIDIA shader heap fix (admin)  (was 2-Fix-NVIDIA-ShaderHeap-RunAsAdmin.bat)
rem    B  Defender exclusion (admin)      (was 2b-Optional-Defender-Exclusion-RunAsAdmin.bat)
rem    3  Play (Series S/X, KBM / Xbox pad / PlayStation pad)  (was 3-, 4-, 5-Play-*.bat)
rem    4  Runtimes (Runtimes.bat)
rem  The environment and the rebar.exe arguments of each profile are read from
rem  reference\*.bat at run time (lib\profile.ps1), not copied here.
rem  Plain cmd + small PowerShell helpers in lib\. See README.md.
rem ===========================================================================
setlocal DisableDelayedExpansion
set "RBAT_BATDIR=%~dp0"
set "RBAT_BATFILE=%~f0"
set "RBAT_LIB=%~dp0lib"
set "RBAT_PS=powershell.exe -NoProfile -ExecutionPolicy Bypass"
if not defined TEMP set "TEMP=%~dp0"
set "RBAT_TMP=%TEMP%\rebar-bat-%RANDOM%%RANDOM%"
set "RBAT_STATE=%RBAT_TMP%-state.cmd"
set "RBAT_PROFCMD=%RBAT_TMP%-profile.cmd"
set "RBAT_RC=0"
set "RBAT_PLAYED=0"
set "RBAT_FROM_REBAR="

if not exist "%RBAT_LIB%\locate.ps1" goto :nolib
set "RBAT_SILENT_ON="
call :silent
if defined RBAT_TEST_WHERE where choice
if /i "%~1"=="/elevated" goto :elevated
if /i "%~1"=="/?" goto :usage
if /i "%~1"=="/help" goto :usage
if /i "%~1"=="--help" goto :usage

title Rebar - launcher
call :locate
if errorlevel 1 goto :quit_err

:menu
echo.
echo  ====================================================================
echo   Rebar - launcher
echo  ====================================================================
call :say "   Game folder : " RBAT_SHOW_GAME
call :say "   rebar.exe   : " RBAT_SHOW_EXE
call :say "   GPU         : " RBAT_SHOW_GPU
call :say "   Last time   : " RBAT_SHOW_LAST
if defined RBAT_EXENOTE call :say "   NOTE        : " RBAT_EXENOTE
if "%RBAT_ADMIN%"=="1" echo   NOTE        : this window is running as administrator. Start the game from a normal window.
echo.
echo    1  Select the game folder                       (step 1)
echo    2  NVIDIA shader heap fix, needs administrator  (step 2)
echo    B  Windows Defender exclusion for the pipeline cache,
echo       optional, needs administrator                (step 2b)
echo    3  Play
echo    4  Runtimes: D3D12, DLSS, FSR, ... (status and download)
echo    Q  Quit
echo.
choice /c 12B34Q /n /m "Your choice: "
if errorlevel 255 goto :quit
if errorlevel 6 goto :quit
if errorlevel 5 goto :m_runtimes
if errorlevel 4 goto :m_play
if errorlevel 3 goto :m_b
if errorlevel 2 goto :m_2
if errorlevel 1 goto :m_1
goto :quit

:m_1
call :step1
goto :menu

:m_2
call :step2
goto :menu

:m_b
call :stepb
goto :menu

:m_play
call :play
if "%RBAT_PLAYED%"=="1" goto :quit_rc
goto :menu

:m_runtimes
if not exist "%RBAT_BATDIR%\Runtimes.bat" goto :m_runtimes_missing
set "RBAT_FROM_REBAR=1"
set "RBAT_RT_BAT=%RBAT_BATDIR%\Runtimes.bat"
call "%%RBAT_RT_BAT%%"
set "RBAT_FROM_REBAR="
goto :menu
:m_runtimes_missing
echo.
echo  ERROR: Runtimes.bat was not found next to Rebar.bat.
call :pause
goto :menu

rem ---------------------------------------------------------------------------
:quit
call :cleanup
endlocal
exit /b 0

:quit_rc
call :cleanup
endlocal & exit /b %RBAT_RC%

:quit_err
call :cleanup
endlocal
exit /b 1

:cleanup
del "%RBAT_STATE%" "%RBAT_PROFCMD%" >nul 2>&1
exit /b 0

:nolib
echo.
echo  ERROR: the helper folder "lib" was not found next to Rebar.bat:
call :say "    " RBAT_LIB
echo  Keep Rebar.bat together with its lib\ and reference\ folders.
echo.
pause
exit /b 9

:usage
echo.
echo  Rebar.bat - unified launcher (menu + guided flow). Run it without arguments.
echo.
echo  Environment overrides:
echo    REBAR_ROOT              runtime root (cache, data, logs, mods, game-dir.txt, controls.ini)
echo                            default: the folder of this .bat
echo    REBAR_EXE               use this rebar.exe
echo    REBAR_RUNTIMES_SCRIPT   use this get-runtimes.ps1
echo  Internal: Rebar.bat /elevated ...  (used by the administrator steps)
echo.
echo  See README.md.
exit /b 0

rem ---------------------------------------------------------------------------
rem  :say "label " VARNAME   - print a label and the value of a variable. The
rem  value goes through delayed expansion so & ^ ( ) ! in paths are harmless.
:say
setlocal EnableDelayedExpansion
echo(%~1!%~2!
endlocal & exit /b 0

:pause
if defined RBAT_NOPAUSE exit /b 0
pause
exit /b 0

:hdr
echo.
echo  ====================================================================
echo   %~1
echo  ====================================================================
exit /b 0

rem  :apply VARNAME - run the temp .cmd of  set "X=..."  lines whose path is in VARNAME. It is UTF-8, so
rem  (the path goes through %%VAR%% because CALL doubles a ^ in a quoted path)
rem  
rem  the console code page is switched for the call and put back after.
:apply
set "RBAT_CP="
for /f "tokens=2 delims=:." %%C in ('chcp ^<nul') do set "RBAT_CP=%%C"
chcp 65001 <nul >nul 2>&1
call "%%%~1%%"
if defined RBAT_CP chcp %RBAT_CP% <nul >nul 2>&1
set "RBAT_CP="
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

rem  :locate - find rebar.exe, the game folder, the GPU, ... (lib\locate.ps1)
:locate
if exist "%RBAT_STATE%" del "%RBAT_STATE%" >nul 2>&1
%RBAT_PS% -File "%RBAT_LIB%\locate.ps1" -Out "%RBAT_STATE%" <nul
if errorlevel 1 goto :locate_failed
if not exist "%RBAT_STATE%" goto :locate_failed
call :apply RBAT_STATE
exit /b 0
:locate_failed
echo.
echo  ERROR: the PowerShell helper lib\locate.ps1 did not run.
echo  Windows PowerShell 5.1 (powershell.exe) is required, and scripts must be
echo  allowed to run from this folder (not blocked, not on a restricted share).
call :pause
exit /b 1

:need_exe
echo.
echo  ERROR: rebar.exe was not found.
echo  Put Rebar.bat beside rebar.exe (or beside bin\rebar.exe), or set REBAR_EXE
echo  to the full path of rebar.exe. See README.md for the places that are searched.
call :pause
exit /b 1

rem ---------------------------------------------------------------------------
rem  STEP 1: select the game folder
:step1
call :hdr "STEP 1: Select the folder containing game_scarlett_master.exe"
%RBAT_PS% -STA -File "%RBAT_LIB%\pick-folder.ps1"
if errorlevel 1 call :step1_hint
call :locate
call :pause
exit /b 0
:step1_hint
echo.
echo  You can also create game-dir.txt yourself, with the full path of the game
echo  folder on one line, in:
call :say "    " RBAT_ROOT
exit /b 0

rem ---------------------------------------------------------------------------
rem  STEP 2: NVIDIA shader heap (rebar.exe nv-profile), needs administrator
:step2
call :hdr "STEP 2: NVIDIA driver shader heap for rebar.exe (prevents 0x887A0005)"
if not defined RBAT_EXE goto :need_exe
call :nvrefresh
call :say "  GPU: " RBAT_SHOW_GPU
if /i "%RBAT_GPU%"=="nvidia" goto :step2_ask
if /i "%RBAT_GPU%"=="unknown" goto :step2_unknown
echo.
echo  No NVIDIA GPU was found, so this step is not needed: skipping.
echo  (AMD and Intel graphics have no such driver setting.)
echo.
choice /c YN /n /m "Run the step anyway? [Y/N] "
if errorlevel 255 exit /b 0
if errorlevel 2 exit /b 0
goto :step2_ask
:step2_unknown
echo.
echo  The graphics adapter could not be identified. If you have an NVIDIA GPU, go on.
:step2_ask
echo.
if defined RBAT_NVLINE call :say "  Current status: " RBAT_NVLINE
call :vramhint
echo.
echo  Choose your GPU VRAM size:
echo    [1] 2048 MiB - 12 GB+ VRAM (RTX 3060 12GB, 4070/4080/4090, 5070/5080/5090)
echo    [2] 1024 MiB -  8-10 GB VRAM (RTX 3070, 3080 10GB, 4060/4060 Ti 8GB)
echo    [3] Cancel
echo.
choice /c 123 /n /m "Press 1, 2 or 3: "
if errorlevel 255 exit /b 0
if errorlevel 3 exit /b 0
if errorlevel 2 goto :step2_1024
set "RBAT_PARAM=2048"
goto :step2_go
:step2_1024
set "RBAT_PARAM=1024"
:step2_go
set "RBAT_ACTION=step2"
call :need_admin
if errorlevel 1 exit /b 0
if "%RBAT_ADMIN%"=="1" call :do_step2
call :nvrefresh
echo.
call :say "  Status now: " RBAT_SHOW_GPU
echo.
echo  Done. Now start the game normally (NOT as administrator).
call :pause
exit /b 0

:vramhint
set "RBAT_GB=0"
if defined RBAT_VRAM_MB set /a "RBAT_GB=%RBAT_VRAM_MB%/1024" 2>nul
if %RBAT_GB% LSS 1 exit /b 0
echo  Windows reports about %RBAT_GB% GB of video memory on this GPU.
if %RBAT_GB% GEQ 11 (echo  Suggestion: [1] 2048 MiB.) else echo  Suggestion: [2] 1024 MiB.
exit /b 0

:nvrefresh
if /i not "%RBAT_GPU%"=="nvidia" exit /b 0
%RBAT_PS% -File "%RBAT_LIB%\nvstatus.ps1" -Out "%RBAT_STATE%" <nul
if errorlevel 1 exit /b 0
call :apply RBAT_STATE
exit /b 0

rem  The part that must run elevated: apply, then verify.
:do_step2
echo.
call :say "  Applying NVIDIA profile (shader heap in MiB): " RBAT_PARAM
echo.
"%RBAT_EXE%" nv-profile --mb %RBAT_PARAM%
echo.
echo  Verifying current status:
"%RBAT_EXE%" nv-profile
exit /b 0

rem  :need_admin - is this window elevated? If not, re-run this .bat elevated
rem  (UAC) for RBAT_ACTION / RBAT_PARAM and wait. Returns 1 when the step was
rem  cancelled or failed (the caller returns to the menu). When this window is
rem  already elevated nothing is started and 0 is returned.
:need_admin
if "%RBAT_ADMIN%"=="1" exit /b 0
set "RBAT_PIPELINES=%RBAT_ROOT%\cache\pipelines"
if defined REBAR_PIPELINE_CACHE_DIR set "RBAT_PIPELINES=%REBAR_PIPELINE_CACHE_DIR%"
echo.
echo  This step needs administrator rights. Windows will ask for permission (UAC)
echo  and run the step in a new window. Say No to cancel: nothing is changed.
echo.
%RBAT_PS% -File "%RBAT_LIB%\elevate.ps1" <nul
set "RBAT_EL=%ERRORLEVEL%"
if "%RBAT_EL%"=="0" exit /b 0
echo.
if "%RBAT_EL%"=="1" echo  Administrator permission was refused or cancelled. Nothing was changed.
if not "%RBAT_EL%"=="1" echo  The administrator window could not be started. Nothing was changed.
echo  Back to the menu. You can also start Rebar.bat with "Run as administrator".
call :pause
exit /b 1

rem ---------------------------------------------------------------------------
rem  STEP 2b: optional Windows Defender exclusion for cache\pipelines
:stepb
call :hdr "OPTIONAL: Windows Defender exclusion for the compiled pipeline cache"
set "RBAT_PIPELINES=%RBAT_ROOT%\cache\pipelines"
if defined REBAR_PIPELINE_CACHE_DIR set "RBAT_PIPELINES=%REBAR_PIPELINE_CACHE_DIR%"
echo.
echo  The first start writes about 75,000 small files (2.5 GB) to:
call :say "    " RBAT_PIPELINES
echo  Defender's real-time protection scans each one. Measured on a
echo  6-core PC it used about 4.5%% of all processor time during that
echo  first compilation, so expect a few percent at most.
echo.
echo  Only this one folder is excluded. It holds compiled shader data,
echo  no programs.
echo.
echo    [1] Add the exclusion
echo    [2] Remove the exclusion
echo    [3] Cancel
echo.
choice /c 123 /n /m "Press 1, 2 or 3: "
if errorlevel 255 exit /b 0
if errorlevel 3 exit /b 0
if errorlevel 2 goto :stepb_remove
set "RBAT_PARAM=add"
goto :stepb_go
:stepb_remove
set "RBAT_PARAM=remove"
:stepb_go
set "RBAT_ACTION=defender"
call :need_admin
if errorlevel 1 exit /b 0
if "%RBAT_ADMIN%"=="1" call :do_defender
call :pause
exit /b 0

:do_defender
echo.
%RBAT_PS% -File "%RBAT_LIB%\defender.ps1" -Action %RBAT_PARAM% <nul
exit /b 0

rem ---------------------------------------------------------------------------
rem  The elevated copy:  Rebar.bat /elevated <action> "<root>" "<exe>" <param> "<pipelines>"
:elevated
title Rebar - administrator step
set "RBAT_ACTION=%~2"
if not "%~3"=="" set "REBAR_ROOT=%~3"
if not "%~4"=="" set "REBAR_EXE=%~4"
set "RBAT_PARAM=%~5"
set "RBAT_PIPELINES=%~6"
call :locate
if errorlevel 1 exit /b 1
if not "%RBAT_ADMIN%"=="1" goto :elevated_notadmin
if /i "%RBAT_ACTION%"=="step2" call :do_step2
if /i "%RBAT_ACTION%"=="defender" call :do_defender
echo.
call :pause
call :cleanup
exit /b 0
:elevated_notadmin
echo.
echo  ERROR: this window is not running as administrator; nothing was changed.
call :pause
call :cleanup
exit /b 1

rem ---------------------------------------------------------------------------
rem  PLAY: guided flow. Missing game folder -> step 1; NVIDIA profile not set ->
rem  offer step 2 once; then Series S/X, Keyboard+Mouse or Gamepad (auto-detect).
:play
set "RBAT_PLAYED=0"
call :locate
if errorlevel 1 exit /b 1
call :hdr "PLAY"
if not defined RBAT_EXE goto :need_exe
if not exist "%RBAT_REFDIR%\" goto :play_noref

if /i "%RBAT_GAMESTATE%"=="ok" goto :play_game_ok
echo.
echo  The game folder is not ready:
call :say "    " RBAT_SHOW_GAME
echo  Choose it now (step 1).
call :step1
if /i not "%RBAT_GAMESTATE%"=="ok" exit /b 1
:play_game_ok

if /i not "%RBAT_GPU%"=="nvidia" goto :play_nv_done
if /i not "%RBAT_NV%"=="notset" goto :play_nv_done
if defined LC_NVOFFERED goto :play_nv_done
echo.
echo  Your NVIDIA GPU has no shader heap setting for rebar.exe yet. Without it
echo  the game can fail with error 0x887A0005. Setting it needs administrator
echo  rights once (step 2). This is offered only this once; menu key 2 does it any time.
echo.
choice /c YN /n /m "Set the NVIDIA shader heap now? [Y/N] "
set "RBAT_ANS=%ERRORLEVEL%"
set "LC_NVOFFERED=1"
call :savechoice
if "%RBAT_ANS%"=="1" call :step2
call :locate
:play_nv_done

if not "%RBAT_ADMIN%"=="1" goto :play_admin_ok
echo.
echo  WARNING: this window is running as administrator. The game should not be
echo  started elevated (file access, overlays and input can misbehave).
echo.
choice /c CB /n /m "[C] continue anyway   [B] back to the menu : "
if errorlevel 255 exit /b 1
if errorlevel 2 exit /b 1
:play_admin_ok

if "%RBAT_REBAR_RUNNING%"=="0" goto :play_running_ok
echo.
echo  WARNING: another rebar.exe is already running (%RBAT_REBAR_RUNNING% process).
echo  Two copies compete for memory and the cache. Close it first.
echo.
choice /c CB /n /m "[C] continue anyway   [B] back to the menu : "
if errorlevel 255 exit /b 1
if errorlevel 2 exit /b 1
:play_running_ok

set "P_CONSOLE="
set "P_INPUT="
set "P_PAD="
if not defined LC_CONSOLE goto :p_ask_console
if not defined LC_INPUT goto :p_ask_console
echo.
call :say "  Last time: " RBAT_SHOW_LAST
choice /c YN /n /m "Start with the same settings as last time? [Y/N] "
if errorlevel 255 exit /b 1
if errorlevel 2 goto :p_ask_console
set "P_CONSOLE=%LC_CONSOLE%"
set "P_INPUT=%LC_INPUT%"
goto :p_input_chosen

:p_ask_console
echo.
echo  Which console profile?
if defined LC_CONSOLE (echo    [S] Xbox Series S profile   [X] Xbox Series X profile   - last time: %LC_CONSOLE%) else echo    [S] Xbox Series S profile   [X] Xbox Series X profile   - [X] if unsure
choice /c SX /n /m "Press S or X: "
if errorlevel 255 exit /b 1
if errorlevel 2 goto :p_x
set "P_CONSOLE=S"
goto :p_ask_input
:p_x
set "P_CONSOLE=X"

:p_ask_input
echo.
choice /c KG /n /m "Input: [K] Keyboard + Mouse   [G] Gamepad : "
if errorlevel 255 exit /b 1
if errorlevel 2 goto :p_pad
set "P_INPUT=kbm"
goto :p_input_chosen
:p_pad
set "P_INPUT=pad"

:p_input_chosen
if /i not "%P_INPUT%"=="pad" goto :p_profile
echo.
echo  Looking for a connected gamepad ...
%RBAT_PS% -File "%RBAT_LIB%\detect-gamepad.ps1" <nul
set "RBAT_DET=%ERRORLEVEL%"
echo.
if "%RBAT_DET%"=="10" goto :p_det_xbox
if "%RBAT_DET%"=="11" goto :p_det_ps
if "%RBAT_DET%"=="12" goto :p_det_both
if "%RBAT_DET%"=="13" goto :p_det_other
goto :p_det_none
:p_det_xbox
echo  Xbox controller detected: using the Xbox profile (A/B/X/Y prompts).
set "P_PAD=xbox"
goto :p_profile
:p_det_ps
echo  PlayStation controller detected: using the PlayStation profile.
set "P_PAD=ps"
goto :p_profile
:p_det_both
echo  Both an Xbox and a PlayStation controller are connected.
choice /c XP /n /m "Which one do you play with? [X] Xbox   [P] PlayStation : "
if errorlevel 255 exit /b 1
if errorlevel 2 goto :p_det_both_ps
set "P_PAD=xbox"
goto :p_profile
:p_det_both_ps
set "P_PAD=ps"
goto :p_profile
:p_det_other
echo  A game controller was found, but it was not recognised as an Xbox or a
echo  PlayStation pad (8BitDo, Logitech, ...). XInput pads usually work as Xbox.
goto :p_det_manual
:p_det_none
if "%RBAT_DET%"=="1" echo  (the gamepad check could not run; treating it as "none found")
echo  *********************************************************************
echo  WARNING: no gamepad was detected.
echo  *********************************************************************
echo  Connect it before the game starts (or later: it is read while playing).
:p_det_manual
if defined LC_PAD echo  Last time you used: %LC_PAD%
echo.
echo    [X] Xbox prompts      (assume an Xbox pad will be connected)
echo    [P] PlayStation prompts (DualSense / DualShock 4)
echo    [K] Keyboard + Mouse instead
echo    [B] Back to the menu
choice /c XPKB /n /m "Press X, P, K or B: "
if errorlevel 255 exit /b 1
if errorlevel 4 exit /b 1
if errorlevel 3 goto :p_det_kbm
if errorlevel 2 goto :p_det_manual_ps
set "P_PAD=xbox"
goto :p_profile
:p_det_manual_ps
set "P_PAD=ps"
goto :p_profile
:p_det_kbm
set "P_INPUT=kbm"

:p_profile
rem  Profile -> reference file: S/X x (KBM -> 3-*, Xbox -> 4-*, PlayStation -> 5-*)
set "RBAT_REFNAME=3-Play-Series%P_CONSOLE%-KBM.bat"
if /i "%P_INPUT%"=="pad" if /i "%P_PAD%"=="xbox" set "RBAT_REFNAME=4-Play-Series%P_CONSOLE%-Gamepad-Xbox.bat"
if /i "%P_INPUT%"=="pad" if /i "%P_PAD%"=="ps" set "RBAT_REFNAME=5-Play-Series%P_CONSOLE%-Gamepad-PS.bat"
set "LC_CONSOLE=%P_CONSOLE%"
set "LC_INPUT=%P_INPUT%"
if /i "%P_INPUT%"=="pad" set "LC_PAD=%P_PAD%"
call :savechoice
call :launch
exit /b 0

:play_noref
echo.
echo  ERROR: the reference folder was not found next to Rebar.bat:
call :say "    " RBAT_REFDIR
echo  The environment and the command line of each profile are read from it at
echo  run time; the flags are not guessed. Nothing was started.
call :pause
exit /b 1

rem  :savechoice - launch-choice.txt next to this .bat
:savechoice
set "RBAT_LCFILE=%RBAT_BATDIR%\launch-choice.txt"
(
echo console=%LC_CONSOLE%
echo input=%LC_INPUT%
echo pad=%LC_PAD%
echo nvoffered=%LC_NVOFFERED%
) > "%RBAT_LCFILE%" 2>nul
exit /b 0

rem  :launch - read the profile, apply it in a private environment, start the game
:launch
setlocal
set "REBAR_ROOT=%RBAT_ROOT%"
set "REBAR_GAME_DIR=%RBAT_GAMEDIR%"
set "REBAR_GAME_EXE=%RBAT_GAMEEXE%"
if not exist "%RBAT_ROOT%\" mkdir "%RBAT_ROOT%" >nul 2>&1
for %%D in (cache data logs mods) do if not exist "%RBAT_ROOT%\%%D\" mkdir "%RBAT_ROOT%\%%D" >nul 2>&1
if not exist "%RBAT_ROOT%\logs\" goto :launch_nowrite

set "RBAT_REF=%RBAT_REFDIR%\%RBAT_REFNAME%"
if not exist "%RBAT_REF%" goto :launch_noref
echo.
call :say "  Reading the profile from: " RBAT_REF
if exist "%RBAT_PROFCMD%" del "%RBAT_PROFCMD%" >nul 2>&1
%RBAT_PS% -File "%RBAT_LIB%\profile.ps1" -Reference "%RBAT_REF%" -OutCmd "%RBAT_PROFCMD%" <nul
if errorlevel 1 goto :launch_profile_failed
if not exist "%RBAT_PROFCMD%" goto :launch_profile_failed
call :apply RBAT_PROFCMD

echo.
echo  Starting Rebar ...
call :say "  Game:     " REBAR_GAME_DIR
call :say "  Data:     " REBAR_DATA_DIR
call :say "  Cache:    " REBAR_CACHE_DIR
echo  In-game:  F10 = Settings, F9 = Overlay, F7 = 1st-Person, Alt+Enter = Fullscreen
if not defined REBAR_CONTROLS_INI goto :launch_ctrl_ok
if exist "%REBAR_CONTROLS_INI%" goto :launch_ctrl_ok
echo.
echo  NOTE: controls.ini was not found; the built-in key layout is used:
call :say "    " REBAR_CONTROLS_INI
if defined RBAT_CTRL_EXAMPLE call :say "    An example to copy and edit: " RBAT_CTRL_EXAMPLE
if not defined RBAT_CTRL_EXAMPLE echo    An example (docs\controls.example.ini) ships with the Rebar sources.
:launch_ctrl_ok
echo.

pushd "%RBAT_ROOT%"
%RBAT_PS% -File "%RBAT_LIB%\run-game.ps1" <nul
set "RBAT_GAMERC=%ERRORLEVEL%"
popd
if "%RBAT_GAMERC%"=="0" goto :launch_done
echo.
echo  Rebar ended with exit code %RBAT_GAMERC%. The log is in:
call :say "    " RBAT_ROOT
echo  (the logs\ folder). Please include it when you report a problem.
call :pause
:launch_done
endlocal & set "RBAT_RC=%RBAT_GAMERC%" & set "RBAT_PLAYED=1"
exit /b 0

:launch_nowrite
echo.
echo  ERROR: cannot create the cache / data / logs / mods folders in:
call :say "    " RBAT_ROOT
echo  Put Rebar in a folder you can write to, or set REBAR_ROOT to one.
call :pause
endlocal
exit /b 1

:launch_noref
echo.
echo  ERROR: the reference launcher for this profile was not found:
call :say "    " RBAT_REF
echo  Nothing was started (the flags are not guessed).
call :pause
endlocal
exit /b 1

:launch_profile_failed
echo.
echo  ERROR: the profile could not be read; nothing was started.
call :pause
endlocal
exit /b 1
