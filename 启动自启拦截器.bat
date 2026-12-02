@echo off
chcp 65001 >nul
cd /d "%~dp0"
start "" /b powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -STA -File "%~dp0StartupGuardGUI.ps1"
