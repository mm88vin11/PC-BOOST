@echo off
title PC-Boost - Game Ready
cd /d "%~dp0"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0PC-Boost.ps1" -Mode game
