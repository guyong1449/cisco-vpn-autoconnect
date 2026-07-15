@echo off
@REM vpn: List all available VPN commands
@REM Usage: vpn
@REM        vpn -h    (detailed help)
"C:\Program Files\PowerShell\7\pwsh.exe" -NoProfile -ExecutionPolicy Bypass -File "%~dp0..\vpn-auto-connect.ps1" -List %*
