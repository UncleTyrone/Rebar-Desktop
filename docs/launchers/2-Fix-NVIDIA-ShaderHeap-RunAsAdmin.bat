@echo off
setlocal
title Rebar - Step 2: Fix NVIDIA Shader Heap (Run as Administrator)
set "REBAR_ROOT=%~dp0"
if "%REBAR_ROOT:~-1%"=="\" set "REBAR_ROOT=%REBAR_ROOT:~0,-1%"

net session >nul 2>&1
if errorlevel 1 (
    echo ====================================================================
    echo  ERROR: Please right-click this file and choose:
    echo         "Run as administrator"
    echo ====================================================================
    echo.
    pause
    exit /b 1
)

echo ====================================================================
echo  STEP 2: Set NVIDIA Driver Shader Heap for rebar.exe (prevents 0x887A0005)
echo ====================================================================
echo.
echo Applying NVIDIA shader heap driver profile to "%REBAR_ROOT%\bin\rebar.exe"...
"%REBAR_ROOT%\bin\rebar.exe" nv-profile
echo.
echo Done! Now launch one of the Play .bat files normally (NOT as administrator).
echo.
pause