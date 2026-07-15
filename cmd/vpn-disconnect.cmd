@echo off
@REM vpn-disconnect: Disconnect VPN
@REM Usage: vpn-disconnect
"C:\Program Files\PowerShell\7\pwsh.exe" -NoProfile -ExecutionPolicy Bypass -File "%~dp0..\vpn-auto-connect.ps1" -Disconnect
