@echo off
rem Opens the installer. All of it can be read: window.ps1 is the window, install.ps1 does the work.
rem With -Text behind its name it asks its questions here instead.
title Install Onyx
if not exist "%~dp0window.ps1" (
  echo Unpack the whole download first, then open this file in the new folder.
  pause
  exit /b 1
)
if /i "%~1"=="-Text" goto text
start "Install Onyx" /min powershell -NoProfile -ExecutionPolicy Bypass -STA -File "%~dp0window.ps1"
exit /b
:text
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0install.ps1"
if errorlevel 1 pause
