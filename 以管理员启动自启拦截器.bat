@echo off
setlocal
set "SG_GUI=%~dp0StartupGuardGUI.ps1"
powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -Command "Start-Process powershell.exe -ArgumentList @('-NoProfile','-ExecutionPolicy','Bypass','-WindowStyle','Hidden','-STA','-File', ('\"' + $env:SG_GUI + '\"')) -Verb RunAs"
