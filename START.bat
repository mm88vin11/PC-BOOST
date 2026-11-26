@echo off
title PC-Boost
cd /d "%~dp0"
if not exist "%~dp0PC-Boost.ps1" (
  echo.
  echo  PC-Boost.ps1 not found. Extract the WHOLE archive to a folder first,
  echo  then run START.bat from that folder.
  echo.
  pause
  exit /b 1
)
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0PC-Boost.ps1"
