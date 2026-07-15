@echo off
@REM vpn-totp: Deprecated - use 'vpn-config totp' instead
@REM This command redirects to vpn-config totp for unified config
echo [!] vpn-totp is deprecated. Use 'vpn-config totp' instead.
echo.
"C:\Program Files\PowerShell\7\pwsh.exe" -NoProfile -ExecutionPolicy Bypass -File "%~dp0..\vpn-auto-connect.ps1" -SaveTOTP
