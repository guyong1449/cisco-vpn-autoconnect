@echo off
@REM vpn-connect: Connect to VPN with DUO 2FA
@REM Usage: vpn-connect              (default: DUO push)
@REM        vpn-connect push         (DUO push)
@REM        vpn-connect passcode     (auto TOTP, fully automatic)
@REM        vpn-connect -Preset dku
@REM        vpn-connect -Preset duke -DuoMethod push
@if "%~1"=="" (
    "C:\Program Files\PowerShell\7\pwsh.exe" -NoProfile -ExecutionPolicy Bypass -File "%~dp0..\vpn-auto-connect.ps1" -Connect
    goto :eof
)
@if /I "%~1"=="push" (
    "C:\Program Files\PowerShell\7\pwsh.exe" -NoProfile -ExecutionPolicy Bypass -File "%~dp0..\vpn-auto-connect.ps1" -Connect -DuoMethod push
    goto :eof
)
@if /I "%~1"=="passcode" (
    "C:\Program Files\PowerShell\7\pwsh.exe" -NoProfile -ExecutionPolicy Bypass -File "%~dp0..\vpn-auto-connect.ps1" -Connect -DuoMethod passcode
    goto :eof
)
@"C:\Program Files\PowerShell\7\pwsh.exe" -NoProfile -ExecutionPolicy Bypass -File "%~dp0..\vpn-auto-connect.ps1" -Connect %*
