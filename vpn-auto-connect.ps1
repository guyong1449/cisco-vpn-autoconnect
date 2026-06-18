# ============================================================
# Cisco Secure Client Auto-Connect Script (with DUO 2FA)
# ============================================================
# Usage:
#   .\vpn-auto-connect.ps1                          # First run: setup credentials
#   .\vpn-auto-connect.ps1 -Connect                 # Auto-connect (DUO push)
#   .\vpn-auto-connect.ps1 -Connect -DuoMethod passcode  # Full auto (TOTP code)
#   .\vpn-auto-connect.ps1 -Disconnect              # Disconnect VPN
#   .\vpn-auto-connect.ps1 -SaveCredentials         # Re-save credentials
#   .\vpn-auto-connect.ps1 -SaveTOTP                # Save TOTP secret (for full auto)
#   .\vpn-auto-connect.ps1 -Status                  # Show connection status
# ============================================================

# ============================================================
# 参数说明 / Parameters
# ============================================================
# -Connect                连接 VPN / Connect to VPN
# -Preset <name>          连接指定预设 / Connect using preset profile: dku, duke
# -Disconnect             断开 VPN / Disconnect VPN
# -DuoMethod <method>     DUO 验证方式 / DUO method: push(推送), passcode(TOTP)
# -Status                 显示连接状态 / Show connection status
# -SaveCredentials        保存凭据 / Save credentials (legacy single-config)
# -SaveTOTP               保存 TOTP 密钥 / Save TOTP secret for auto passcode
# -Reconfigure            清除配置重新设置 / Clear config and re-setup
# -List                   列出所有命令 / List all commands
# -Help                   显示帮助 / Show detailed help
# -Add                    添加新 Profile / Add new VPN profile
# -Ls                     列出所有 Profile / List all profiles
# -Use <name>             切换 Profile / Switch active profile
# -Rm <name>              删除 Profile / Remove profile
# -Edit <name>            编辑 Profile / Edit profile
# -Set <key> -SetValue <v> 修改单个设置 / Change single setting (server/group/port/protocol/user/duo)
# ============================================================

[CmdletBinding()]
param(
    [string]$VpnServer,
    [string]$VpnGroup,
    [ValidateSet("push", "passcode")]
    [string]$DuoMethod = "push",
    [ValidateSet("dku", "duke")]
    [string]$Preset,
    [string]$ProfileName,
    [string]$Username,
    [string]$Password,
    [string]$Server,
    [string]$Group,
    [string]$Port,
    [string]$Protocol,
    [string]$PushTo,
    [switch]$Connect,
    [switch]$Disconnect,
    [switch]$SaveCredentials,
    [switch]$SaveTOTP,
    [switch]$Status,
    [switch]$Help,
    [switch]$List,
    [switch]$Reconfigure,
    # Multi-profile commands
    [switch]$Add,
    [switch]$Ls,
    [string]$Use,
    [string]$Rm,
    [string]$Edit,
    # One-click settings
    [string]$Set,
    [string]$SetValue,
    [switch]$Config,
    [switch]$ConfigJson,
    [switch]$Brief,
    [switch]$Reset,
    [switch]$MigrateOnly,
    [switch]$ProfileUpsert,
    [switch]$PreservePassword,
    [switch]$SetActive,
    [switch]$Force,
    [switch]$LoadFunctionsOnly
)

# ============================================================
# 全局配置路径 / Global config paths
# ============================================================
$VpnCliPath = "C:\Program Files (x86)\Cisco\Cisco Secure Client\vpncli.exe"
$ConfigDir  = "$env:USERPROFILE\.vpn-auto-connect"
$CredFile   = "$ConfigDir\credentials.xml"
$ConfigFile = "$ConfigDir\config.json"
$TotpFile   = "$ConfigDir\totp.xml"
$ProfilesDir      = "$ConfigDir\profiles"
$ProfilesIndex    = "$ConfigDir\profiles.json"
$ActiveProfileFile = "$ConfigDir\active_profile"
$CiscoVpnStateFiles = @(
    "$env:ProgramData\Cisco\Cisco Secure Client\VPN\ConfigParam.bin",
    "$env:ProgramData\Cisco\Cisco Secure Client\VPN\routechangesv4.bin",
    "$env:ProgramData\Cisco\Cisco Secure Client\VPN\routechangesv6.bin"
)
$CiscoVpnLogSearchPaths = @(
    "$env:ProgramData\Cisco\Cisco Secure Client\Logs",
    "$env:ProgramData\Cisco\Cisco Secure Client\Log",
    "$env:ProgramData\Cisco\Cisco Secure Client\VPN\Logs",
    "$env:ProgramData\Cisco\Cisco Secure Client\VPN",
    "$env:ProgramData\Cisco\Cisco AnyConnect Secure Mobility Client\Logs",
    "$env:ProgramData\Cisco\Cisco AnyConnect Secure Mobility Client\VPN\Logs"
)
$VpnSessionLimitSeconds = 24 * 60 * 60
$VpnDiagnosticLogDir = Join-Path $ConfigDir 'logs'
$script:VpnDiagnosticLogPath = $null

# ---------- Init Directory ----------
if (-not (Test-Path $ConfigDir)) {
    New-Item -ItemType Directory -Path $ConfigDir -Force | Out-Null
    # Restrict directory permissions to current user only
    icacls $ConfigDir /inheritance:r /grant:r "${env:USERNAME}:(OI)(CI)F" | Out-Null
}
if (-not (Test-Path $VpnDiagnosticLogDir)) {
    New-Item -ItemType Directory -Path $VpnDiagnosticLogDir -Force | Out-Null
}

# ============================================================
# 配置管理 / Config Management
# ============================================================
# 配置文件: ~/.vpn-auto-connect/config.json
# 格式: {"Server": "vpn.example.com", "Group": "", "Port": "443", "Protocol": "ssl"}

function Save-Config {
    # 保存 VPN 服务器配置到 config.json / Save VPN server config to config.json
    param($Server, $Group, $Port, $Protocol)
    $config = @{
        Server   = $Server
        Group    = $Group
        Port     = $Port
        Protocol = $Protocol
    }
    $config | ConvertTo-Json | Set-Content $ConfigFile -Encoding UTF8
}

function Load-Config {
    # 加载 VPN 服务器配置 / Load VPN server config from config.json
    if (Test-Path $ConfigFile) {
        return Get-Content $ConfigFile -Raw | ConvertFrom-Json
    }
    return $null
}

# ---------- Multi-Profile Management ----------
function Get-ProfilesIndex {
    if (Test-Path $ProfilesIndex) {
        $parsed = Get-Content $ProfilesIndex -Raw | ConvertFrom-Json
        if ($null -eq $parsed) { return @() }
        if ($parsed -is [string]) { return @($parsed) }
        return @($parsed)
    }
    return @()
}

function Save-ProfilesIndex {
    param($Index)
    $normalized = @($Index | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) })
    $json = ConvertTo-Json -InputObject $normalized -Depth 3
    if ($json -notmatch '^\s*\[') {
        $json = "[$json]"
    }
    $json | Set-Content $ProfilesIndex -Encoding UTF8
}

function Get-ActiveProfile {
    if (Test-Path $ActiveProfileFile) {
        return (Get-Content $ActiveProfileFile -Raw).Trim()
    }
    return $null
}

function Set-ActiveProfile {
    param([string]$Name)
    $Name | Set-Content $ActiveProfileFile -Encoding UTF8
}

function Test-ProfileComplete {
    param($Config, $CredData)
    return (
        $Config.Server -and
        $Config.Port -and
        $Config.Protocol -and
        $CredData.Username
    )
}

function Get-ProfileDir {
    param([string]$Name)
    return "$ProfilesDir\$Name"
}

function Migrate-LegacyConfigIfNeeded {
    # One-time migration: move legacy root files into profiles/default
    $index = Get-ProfilesIndex
    $hasLegacy = (Test-Path $ConfigFile) -or (Test-Path $CredFile)
    if ($index.Count -gt 0 -or -not $hasLegacy) { return }

    Write-Host "[..] Migrating legacy config to profiles/default..." -ForegroundColor Yellow
    $profileDir = Get-ProfileDir "default"
    New-Item -ItemType Directory -Path $profileDir -Force | Out-Null

    if (Test-Path $ConfigFile) { Copy-Item $ConfigFile "$profileDir\config.json" -Force }
    if (Test-Path $CredFile)  { Copy-Item $CredFile  "$profileDir\credentials.xml" -Force }
    if (Test-Path $TotpFile)  { Copy-Item $TotpFile  "$profileDir\totp.xml" -Force }

    Save-ProfilesIndex @("default")
    Set-ActiveProfile "default"
    Write-Host "[OK] Migrated to profile 'default'" -ForegroundColor Green
}

function Normalize-ProfileName {
    param([string]$Name)
    if (-not $Name) { return "" }
    return ($Name -replace '[^a-zA-Z0-9_-]', '')
}

function Get-ProfileDisplayName {
    param([string]$Name)
    if ($Name -eq "dku") { return "DKU VPN" }
    if ($Name -eq "duke") { return "Duke VPN" }
    return $Name
}

function Test-PresetProfileName {
    param([string]$Name)
    return $Name -in @("dku", "duke")
}

function Get-PresetProfileServer {
    param([string]$Name)
    switch ($Name) {
        "dku" { return "portal.dukekunshan.edu.cn" }
        "duke" { return "vpn.duke.edu" }
        default { return "" }
    }
}

function Get-ProfileConfigPath {
    param([string]$Name)
    return "$(Get-ProfileDir $Name)\config.json"
}

function Get-ProfileCredPath {
    param([string]$Name)
    return "$(Get-ProfileDir $Name)\credentials.xml"
}

function Get-ProfileTotpPath {
    param([string]$Name)
    return "$(Get-ProfileDir $Name)\totp.xml"
}

function Get-ProfileConfigObject {
    param([string]$Name)
    $configPath = Get-ProfileConfigPath $Name
    if (-not (Test-Path $configPath)) { return $null }
    return Get-Content $configPath -Raw | ConvertFrom-Json
}

function Get-ProfileCredObject {
    param([string]$Name)
    $credPath = Get-ProfileCredPath $Name
    if (-not (Test-Path $credPath)) { return $null }
    try {
        return Get-Content $credPath -Raw | ConvertFrom-Json
    } catch {
        return $null
    }
}

function Get-ProfileSnapshot {
    param(
        [string]$Name,
        [string]$ActiveProfile
    )

    $cfg = Get-ProfileConfigObject $Name
    $cred = Get-ProfileCredObject $Name
    $pushTo = ""
    $duoMethod = "push"
    if ($cfg) {
        if ($cfg.PSObject.Properties.Name -contains 'DuoPushTarget' -and $cfg.DuoPushTarget) {
            $pushTo = $cfg.DuoPushTarget
        }
        if ($cfg.PSObject.Properties.Name -contains 'DuoMethod' -and $cfg.DuoMethod) {
            $duoMethod = $cfg.DuoMethod
        }
    }

    return [PSCustomObject]@{
        name        = $Name
        displayName = (Get-ProfileDisplayName $Name)
        isActive    = ($Name -eq $ActiveProfile)
        username    = if ($cred) { $cred.Username } else { "" }
        hasPassword = [bool]($cred -and $cred.Password)
        server      = if ($cfg) { $cfg.Server } else { "" }
        port        = if ($cfg) { $cfg.Port } else { "" }
        protocol    = if ($cfg) { $cfg.Protocol } else { "" }
        group       = if ($cfg) { $cfg.Group } else { "" }
        duoMethod   = $duoMethod
        pushTo      = $pushTo
        hasTotp     = (Test-Path (Get-ProfileTotpPath $Name))
    }
}

function Get-ProfileSnapshots {
    $index = Get-ProfilesIndex
    $active = Get-ActiveProfile
    $profiles = @()
    foreach ($name in $index) {
        $profiles += Get-ProfileSnapshot -Name $name -ActiveProfile $active
    }
    return [PSCustomObject]@{
        activeProfile = $active
        profiles      = $profiles
    }
}

function Save-VpnProfileCore {
    param(
        [string]$Name,
        [string]$Server,
        [string]$Group,
        [string]$Port,
        [string]$Protocol,
        [string]$Username,
        [string]$Password,
        [string]$DuoMethod,
        [string]$PushTo,
        [switch]$PreservePassword,
        [switch]$SetActive
    )

    $normalizedName = Normalize-ProfileName -Name $Name
    if (-not $normalizedName) { throw "Profile name cannot be empty." }
    if (-not $Server) { throw "Server is required." }
    if (-not $Port) { $Port = "443" }
    if (-not $Protocol) { $Protocol = "ssl" }
    if ($Protocol -notin @("ssl", "ipsec", "any")) { throw "Protocol must be: ssl, ipsec, or any." }
    if (-not $Username) { throw "Username is required." }

    $resolvedDuo = if ($DuoMethod) { $DuoMethod.ToLowerInvariant() } else { "push" }
    if (-not (Test-SupportedDuoMethod -Method $resolvedDuo)) {
        throw "DUO method must be: push or passcode."
    }

    $normalizedPushTo = $null
    if ($PSBoundParameters.ContainsKey('PushTo')) {
        if (-not $PushTo -or $PushTo -in @("-", "clear", "none")) {
            $normalizedPushTo = ""
        } else {
            $normalizedPushTo = Normalize-DuoPushTarget -Value $PushTo
            if (-not $normalizedPushTo) {
                throw "PushTo must be a Cisco DUO menu number such as 1 or 2."
            }
        }
    }

    $profileDir = Get-ProfileDir $normalizedName
    $configPath = Get-ProfileConfigPath $normalizedName
    $credPath = Get-ProfileCredPath $normalizedName
    $existingCred = Get-ProfileCredObject $normalizedName

    if ($PreservePassword -and -not $existingCred) {
        throw "Cannot preserve password because no saved credentials exist for profile '$normalizedName'."
    }
    if (-not $PreservePassword -and -not $PSBoundParameters.ContainsKey('Password')) {
        throw "Password is required unless -PreservePassword is used."
    }

    New-Item -ItemType Directory -Path $profileDir -Force | Out-Null

    $config = [ordered]@{
        Server    = $Server
        Group     = $Group
        Port      = $Port
        Protocol  = $Protocol
        DuoMethod = $resolvedDuo
    }
    if ($PSBoundParameters.ContainsKey('PushTo') -and $normalizedPushTo) {
        $config.DuoPushTarget = $normalizedPushTo
    }
    $config | ConvertTo-Json | Set-Content $configPath -Encoding UTF8

    if ($PreservePassword) {
        $credObject = [PSCustomObject]@{
            Server   = $Server
            Username = $Username
            Password = $existingCred.Password
        }
    } else {
        $credObject = [PSCustomObject]@{
            Server   = $Server
            Username = $Username
            Password = (Encrypt-String $Password)
        }
    }
    $credObject | ConvertTo-Json | Set-Content $credPath -Encoding UTF8

    $index = @()
    $existingIndex = Get-ProfilesIndex
    if ($existingIndex) { $index = @($existingIndex) }
    if ($index -notcontains $normalizedName) {
        $index += $normalizedName
        Save-ProfilesIndex $index
    }

    $active = Get-ActiveProfile
    if ($SetActive -or -not $active) {
        Set-ActiveProfile $normalizedName
    }

    return Get-ProfileSnapshot -Name $normalizedName -ActiveProfile (Get-ActiveProfile)
}

function Add-VpnProfile {
    Write-Host ""
    Write-Host "=== Add New VPN Profile ===" -ForegroundColor Yellow
    Write-Host ""

    $name = Read-Host "Profile name (e.g. dku, company, home-lab)"
    if (-not $name) { Write-Host "[!!] Name cannot be empty" -ForegroundColor Red; return }
    $name = Normalize-ProfileName -Name $name

    # Check if profile already exists
    $existing = Get-ProfilesIndex
    if ($existing -contains $name) {
        Write-Host "[!!] Profile '$name' already exists. Use 'vpn-config set' to modify." -ForegroundColor Red
        return
    }

    Write-Host ""
    Write-Host "[1/4] VPN Server" -ForegroundColor Cyan
    $server = Read-Host "  Server address"
    if (-not $server) { Write-Host "[!!] Server is required" -ForegroundColor Red; return }

    Write-Host ""
    Write-Host "[2/4] VPN Group" -ForegroundColor Cyan
    $group = Read-Host "  Group (blank to skip)"

    Write-Host ""
    Write-Host "[3/4] Port" -ForegroundColor Cyan
    $port = Read-Host "  Port (Enter for 443)"
    if (-not $port) { $port = "443" }

    Write-Host ""
    Write-Host "[4/4] Protocol" -ForegroundColor Cyan
    $protocol = Read-Host "  Protocol (ssl/ipsec/any, Enter for ssl)"
    if (-not $protocol) { $protocol = "ssl" }

    Write-Host ""
    Write-Host "[*] Optional: DUO Push target menu number" -ForegroundColor Gray
    Write-Host "    Mainly needed when your DUO account has multiple phone numbers." -ForegroundColor DarkGray
    Write-Host "    Default is 1. Enter the Cisco DUO menu number you prefer, such as 1 or 2." -ForegroundColor DarkGray
    Write-Host "    If you only have one approved phone, leave blank and skip it." -ForegroundColor DarkGray
    $duoPushTarget = Read-Host "  Push target number (optional; default 1 for multi-phone accounts)"
    if ($duoPushTarget) { $duoPushTarget = Normalize-DuoPushTarget -Value $duoPushTarget.Trim() }

    Write-Host ""
    Write-Host "[*] Optional: default DUO method" -ForegroundColor Gray
    $duoMethod = Read-Host "  DUO method (push/passcode, Enter for push)"
    if (-not $duoMethod) { $duoMethod = "push" }

    Write-Host ""
    $username = Read-Host "Username"
    $securePassword = Read-Host "Password" -AsSecureString
    $BSTR = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($securePassword)
    $plainPassword = [System.Runtime.InteropServices.Marshal]::PtrToStringBSTR($BSTR)
    [System.Runtime.InteropServices.Marshal]::ZeroFreeBSTR($BSTR)

    $snapshot = Save-VpnProfileCore -Name $name -Server $server -Group $group -Port $port -Protocol $protocol `
        -Username $username -Password $plainPassword -DuoMethod $duoMethod -PushTo $duoPushTarget -SetActive

    if (Test-Path $TotpFile) {
        Copy-Item $TotpFile (Get-ProfileTotpPath $snapshot.name) -Force
    }

    Write-Host "[OK] Profile '$($snapshot.name)' created" -ForegroundColor Green
    Write-Host "     Server: $server" -ForegroundColor Gray
    Write-Host "     Use: vpn-config use $($snapshot.name)" -ForegroundColor Gray
}

function Use-VpnProfile {
    param([string]$Name)
    if (-not $Name) {
        Write-Host "[!!] Usage: vpn-use <profile-name>" -ForegroundColor Red
        return
    }
    $index = Get-ProfilesIndex
    if ($index -notcontains $Name) {
        Write-Host "[!!] Profile '$Name' not found. Available: $($index -join ', ')" -ForegroundColor Red
        return
    }
    Set-ActiveProfile $Name
    Write-Host "[OK] Active profile: $Name" -ForegroundColor Green
}

function Show-Config {
    param([switch]$Brief)

    $snapshot = Get-ProfileSnapshots
    $index = @($snapshot.profiles)
    $active = $snapshot.activeProfile

    if ($Brief) {
        # Compact profile list (replaces vpn-ls)
        if ($index.Count -eq 0) {
            Write-Host "[!!] No profiles configured. Run: vpn-config add" -ForegroundColor Yellow
            return
        }
        Write-Host ""
        Write-Host "VPN Profiles:" -ForegroundColor Cyan
        Write-Host "-------------------------------------------" -ForegroundColor DarkGray
        foreach ($profile in $index) {
            $marker = if ($profile.isActive) { " *" } else { "  " }
            $serverInfo = if ($profile.server) { "$($profile.server):$($profile.port)" } else { "(incomplete)" }
            $color = if ($profile.isActive) { "Green" } else { "Gray" }
            Write-Host "$marker$($profile.name)" -NoNewline -ForegroundColor $color
            Write-Host "  $serverInfo" -ForegroundColor DarkGray
        }
        Write-Host "-------------------------------------------" -ForegroundColor DarkGray
        Write-Host "  * = active profile" -ForegroundColor Gray
        Write-Host ""
        return
    }

    Write-Host ""
    Write-Host "=== VPN Configuration ===" -ForegroundColor Cyan
    Write-Host ""

    # Active profile
    if ($active) {
        Write-Host "Active Profile: $active" -ForegroundColor Green
    } else {
        Write-Host "Active Profile: (none)" -ForegroundColor Yellow
    }

    # TOTP status (check profile first, then global)
    $hasTotp = $false
    if ($active) { $hasTotp = Test-Path (Get-ProfileTotpPath $active) }
    if (-not $hasTotp) { $hasTotp = Test-Path $TotpFile }
    $totpStatus = if ($hasTotp) { "saved" } else { "not set" }
    Write-Host "TOTP Secret:    $totpStatus" -ForegroundColor $(if ($hasTotp) { "Green" } else { "Yellow" })
    Write-Host "Push Target:    optional DUO menu number for multiple-phone accounts" -ForegroundColor DarkGray

    Write-Host ""

    # Profiles
    if ($index.Count -eq 0) {
        Write-Host "[!!] No profiles configured. Run: vpn-config add" -ForegroundColor Yellow
        Write-Host ""
        return
    }

    Write-Host "Profiles ($($index.Count)):" -ForegroundColor Cyan
    Write-Host "-------------------------------------------" -ForegroundColor DarkGray

    foreach ($profile in $index) {
        $marker = if ($profile.isActive) { " *" } else { "  " }
        $color = if ($profile.isActive) { "Green" } else { "White" }
        Write-Host "$marker$($profile.name)" -ForegroundColor $color

        Write-Host "    NetID:      $(if ($profile.username) { $profile.username } else { '-' })" -ForegroundColor Gray
        Write-Host "    Password:   $(if ($profile.hasPassword) { '(saved)' } else { '(none)' })" -ForegroundColor Gray
        Write-Host "    Server:     $(if ($profile.server) { $profile.server } else { '-' })" -ForegroundColor Gray
        Write-Host "    Port:       $(if ($profile.port) { $profile.port } else { '-' })" -ForegroundColor Gray
        Write-Host "    Protocol:   $(if ($profile.protocol) { $profile.protocol } else { '-' })" -ForegroundColor Gray
        Write-Host "    Group:      $(if ($profile.group -ne $null -and $profile.group -ne '') { $profile.group } else { '-' })" -ForegroundColor Gray
        Write-Host "    DUO Method: $(if ($profile.duoMethod) { $profile.duoMethod } else { 'push' })" -ForegroundColor Gray
        Write-Host "    PushTo:     $(if ($profile.pushTo) { $profile.pushTo } else { '(blank, auto)' })" -ForegroundColor Gray
        Write-Host "    TOTP:       $(if ($profile.hasTotp) { '(saved)' } else { '(not set)' })" -ForegroundColor Gray
        Write-Host "                optional menu number; leave blank if only one DUO phone is enrolled" -ForegroundColor DarkGray

        Write-Host ""
    }

    Write-Host "-------------------------------------------" -ForegroundColor DarkGray
    Write-Host "  * = active profile" -ForegroundColor Gray
    Write-Host "  PushTo = optional DUO menu number (1/2/3...); leave blank if only one phone is enrolled" -ForegroundColor Gray
    Write-Host ""
}

function Remove-VpnProfile {
    param([string]$Name, [switch]$Force)
    if (-not $Name) {
        Write-Host "[!!] Usage: vpn-rm <profile-name>" -ForegroundColor Red
        return
    }
    $index = Get-ProfilesIndex
    if ($index -notcontains $Name) {
        Write-Host "[!!] Profile '$Name' not found" -ForegroundColor Red
        return
    }

    if (-not $Force) {
        $confirm = Read-Host "Delete profile '$Name'? (y/N)"
        if ($confirm -ne "y") { return }
    }

    # Remove profile directory
    $profileDir = Get-ProfileDir $Name
    if (Test-Path $profileDir) {
        Remove-Item $profileDir -Recurse -Force
    }

    # Update index
    $index = $index | Where-Object { $_ -ne $Name }
    Save-ProfilesIndex $index

    # Clear active if it was the deleted one
    if ((Get-ActiveProfile) -eq $Name) {
        if ($index.Count -gt 0) {
            Set-ActiveProfile $index[0]
        } else {
            Remove-Item $ActiveProfileFile -Force -ErrorAction SilentlyContinue
        }
    }

    Write-Host "[OK] Profile '$Name' deleted" -ForegroundColor Green
}

function Edit-VpnProfile {
    param([string]$Name)
    if (-not $Name) {
        Write-Host "[!!] Usage: vpn-edit <profile-name>" -ForegroundColor Red
        return
    }
    $index = Get-ProfilesIndex
    if ($index -notcontains $Name) {
        Write-Host "[!!] Profile '$Name' not found" -ForegroundColor Red
        return
    }

    $config = Get-ProfileConfigObject $Name
    $cred = Get-ProfileCredObject $Name

    Write-Host ""
    Write-Host "=== Edit Profile: $Name ===" -ForegroundColor Yellow
    Write-Host "  Current server:   $($config.Server)" -ForegroundColor Gray
    Write-Host "  Current group:    $($config.Group)" -ForegroundColor Gray
    Write-Host "  Current port:     $($config.Port)" -ForegroundColor Gray
    Write-Host "  Current protocol: $($config.Protocol)" -ForegroundColor Gray
    Write-Host "  Current DUO:      $($config.DuoMethod)" -ForegroundColor Gray
    Write-Host "  Current PushTo:   $($config.DuoPushTarget)" -ForegroundColor Gray
    Write-Host ""

    $server = Read-Host "New server (Enter to keep)"
    if (-not $server) { $server = $config.Server }

    $group = Read-Host "New group (Enter to keep, '-' to clear)"
    if ($group -eq "-") { $group = "" }
    elseif (-not $group) { $group = $config.Group }

    $port = Read-Host "New port (Enter to keep)"
    if (-not $port) { $port = $config.Port }

    $protocol = Read-Host "New protocol (Enter to keep)"
    if (-not $protocol) { $protocol = $config.Protocol }

    $duoMethod = Read-Host "New DUO method (Enter to keep)"
    if (-not $duoMethod) { $duoMethod = $config.DuoMethod }

    Write-Host "Optional: DUO push target menu number, mainly for multiple-phone accounts." -ForegroundColor DarkGray
    Write-Host "          Default is 1. Enter the Cisco DUO menu number you want, such as 1 or 2." -ForegroundColor DarkGray
    $existingPushTarget = if ($config.PSObject.Properties.Name -contains 'DuoPushTarget') { $config.DuoPushTarget } else { "" }
    $pushTarget = Read-Host "New push target number (Enter to keep, '-' to clear)"
    if (-not $pushTarget) {
        $pushTarget = $existingPushTarget
    } elseif ($pushTarget -eq "-") {
        $pushTarget = ""
    }

    # Update credentials if requested
    $changeCred = Read-Host "Update credentials? (y/N)"
    $username = if ($cred) { $cred.Username } else { "" }
    $plainPassword = $null
    if ($changeCred -eq "y") {
        $newUsername = Read-Host "New username"
        if ($newUsername) { $username = $newUsername }
        $securePassword = Read-Host "New password" -AsSecureString
        $BSTR = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($securePassword)
        $plainPassword = [System.Runtime.InteropServices.Marshal]::PtrToStringBSTR($BSTR)
        [System.Runtime.InteropServices.Marshal]::ZeroFreeBSTR($BSTR)
    }

    if (-not $username) { $username = Read-Host "Username" }
    if ($changeCred -eq "y") {
        Save-VpnProfileCore -Name $Name -Server $server -Group $group -Port $port -Protocol $protocol `
            -Username $username -Password $plainPassword -DuoMethod $duoMethod -PushTo $pushTarget | Out-Null
    } else {
        Save-VpnProfileCore -Name $Name -Server $server -Group $group -Port $port -Protocol $protocol `
            -Username $username -DuoMethod $duoMethod -PushTo $pushTarget -PreservePassword | Out-Null
    }

    Write-Host "[OK] Profile '$Name' updated" -ForegroundColor Green
}

function Set-VpnSetting {
    param([string]$Key, [string]$Value)

    # Determine which config to modify
    $active = Get-ActiveProfile
    if ($active) {
        $profileDir = Get-ProfileDir $active
        $configFile = "$profileDir\config.json"
        $credFile = "$profileDir\credentials.xml"
        $scope = "profile '$active'"
    } else {
        $configFile = $ConfigFile
        $credFile = $CredFile
        $scope = "global"
    }

    if (-not (Test-Path $configFile)) {
        Write-Host "[!!] No config found. Run 'vpn-config add' or 'vpn-config reset-all' first." -ForegroundColor Red
        return
    }

    if (-not $active) {
        $config = Get-Content $configFile -Raw | ConvertFrom-Json
        switch ($Key) {
            "server" { $config.Server = $Value; Write-Host "[OK] Server set to: $Value ($scope)" -ForegroundColor Green }
            "group" { $config.Group = $Value; Write-Host "[OK] Group set to: $Value ($scope)" -ForegroundColor Green }
            "port" { $config.Port = $Value; Write-Host "[OK] Port set to: $Value ($scope)" -ForegroundColor Green }
            "protocol" {
                if ($Value -notin @("ssl", "ipsec", "any")) {
                    Write-Host "[!!] Protocol must be: ssl, ipsec, or any" -ForegroundColor Red
                    return
                }
                $config.Protocol = $Value
                Write-Host "[OK] Protocol set to: $Value ($scope)" -ForegroundColor Green
            }
            "user" {
                $username = Read-Host "New username"
                $securePassword = Read-Host "New password" -AsSecureString
                $BSTR = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($securePassword)
                $plainPassword = [System.Runtime.InteropServices.Marshal]::PtrToStringBSTR($BSTR)
                [System.Runtime.InteropServices.Marshal]::ZeroFreeBSTR($BSTR)
                $credObject = [PSCustomObject]@{
                    Server   = $config.Server
                    Username = $username
                    Password = (Encrypt-String $plainPassword)
                }
                $credObject | ConvertTo-Json | Set-Content $credFile -Encoding UTF8
                Write-Host "[OK] Credentials updated ($scope)" -ForegroundColor Green
                return
            }
            "duo" {
                if ($Value -notin @("push", "passcode")) {
                    Write-Host "[!!] DUO method must be: push or passcode" -ForegroundColor Red
                    return
                }
                $config | Add-Member -NotePropertyName "DuoMethod" -NotePropertyValue $Value -Force
                Write-Host "[OK] Default DUO method set to: $Value ($scope)" -ForegroundColor Green
            }
            "push-target" {
                if (-not $Value -or $Value -in @("-", "clear", "none")) {
                    if ($config.PSObject.Properties.Name -contains 'DuoPushTarget') {
                        $config.PSObject.Properties.Remove('DuoPushTarget')
                    }
                    Write-Host "[OK] DUO push target cleared ($scope)" -ForegroundColor Green
                } else {
                    $targetNumber = Normalize-DuoPushTarget -Value $Value
                    if (-not $targetNumber) {
                        Write-Host "[!!] Push target must be a Cisco DUO menu number such as 1 or 2" -ForegroundColor Red
                        return
                    }
                    $config | Add-Member -NotePropertyName "DuoPushTarget" -NotePropertyValue $targetNumber -Force
                    Write-Host "[OK] DUO push target set to: $targetNumber ($scope)" -ForegroundColor Green
                }
            }
            default {
                Write-Host "[!!] Unknown setting: $Key" -ForegroundColor Red
                Write-Host "     Valid keys: server, group, port, protocol, user, duo, push-target" -ForegroundColor Gray
                return
            }
        }
        $config | ConvertTo-Json | Set-Content $configFile -Encoding UTF8
        return
    }

    $config = Get-Content $configFile -Raw | ConvertFrom-Json
    $credData = $null
    if (Test-Path $credFile) {
        try {
            $credData = Get-Content $credFile -Raw | ConvertFrom-Json
        } catch {
            $credData = $null
        }
    }
    $currentUsername = if ($credData) { $credData.Username } else { "" }
    $currentPassword = if ($credData) { $credData.Password } else { "" }

    switch ($Key) {
        "server" {
            Save-VpnProfileCore -Name $active -Server $Value -Group $config.Group -Port $config.Port -Protocol $config.Protocol `
                -Username $currentUsername -DuoMethod $config.DuoMethod -PushTo $config.DuoPushTarget -PreservePassword | Out-Null
            Write-Host "[OK] Server set to: $Value ($scope)" -ForegroundColor Green
            return
        }
        "group" {
            Save-VpnProfileCore -Name $active -Server $config.Server -Group $Value -Port $config.Port -Protocol $config.Protocol `
                -Username $currentUsername -DuoMethod $config.DuoMethod -PushTo $config.DuoPushTarget -PreservePassword | Out-Null
            Write-Host "[OK] Group set to: $Value ($scope)" -ForegroundColor Green
            return
        }
        "port" {
            Save-VpnProfileCore -Name $active -Server $config.Server -Group $config.Group -Port $Value -Protocol $config.Protocol `
                -Username $currentUsername -DuoMethod $config.DuoMethod -PushTo $config.DuoPushTarget -PreservePassword | Out-Null
            Write-Host "[OK] Port set to: $Value ($scope)" -ForegroundColor Green
            return
        }
        "protocol" {
            if ($Value -notin @("ssl", "ipsec", "any")) {
                Write-Host "[!!] Protocol must be: ssl, ipsec, or any" -ForegroundColor Red
                return
            }
            Save-VpnProfileCore -Name $active -Server $config.Server -Group $config.Group -Port $config.Port -Protocol $Value `
                -Username $currentUsername -DuoMethod $config.DuoMethod -PushTo $config.DuoPushTarget -PreservePassword | Out-Null
            Write-Host "[OK] Protocol set to: $Value ($scope)" -ForegroundColor Green
            return
        }
        "user" {
            $username = Read-Host "New username"
            $securePassword = Read-Host "New password" -AsSecureString
            $BSTR = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($securePassword)
            $plainPassword = [System.Runtime.InteropServices.Marshal]::PtrToStringBSTR($BSTR)
            [System.Runtime.InteropServices.Marshal]::ZeroFreeBSTR($BSTR)

            Save-VpnProfileCore -Name $active -Server $config.Server -Group $config.Group -Port $config.Port -Protocol $config.Protocol `
                -Username $username -Password $plainPassword -DuoMethod $config.DuoMethod -PushTo $config.DuoPushTarget | Out-Null
            Write-Host "[OK] Credentials updated ($scope)" -ForegroundColor Green
            return
        }
        "duo" {
            if ($Value -notin @("push", "passcode")) {
                Write-Host "[!!] DUO method must be: push or passcode" -ForegroundColor Red
                return
            }
            Save-VpnProfileCore -Name $active -Server $config.Server -Group $config.Group -Port $config.Port -Protocol $config.Protocol `
                -Username $currentUsername -DuoMethod $Value -PushTo $config.DuoPushTarget -PreservePassword | Out-Null
            Write-Host "[OK] Default DUO method set to: $Value ($scope)" -ForegroundColor Green
            return
        }
        "push-target" {
            if (-not $Value -or $Value -in @("-", "clear", "none")) {
                Save-VpnProfileCore -Name $active -Server $config.Server -Group $config.Group -Port $config.Port -Protocol $config.Protocol `
                    -Username $currentUsername -DuoMethod $config.DuoMethod -PushTo "" -PreservePassword | Out-Null
                Write-Host "[OK] DUO push target cleared ($scope)" -ForegroundColor Green
            } else {
                $targetNumber = Normalize-DuoPushTarget -Value $Value
                if (-not $targetNumber) {
                    Write-Host "[!!] Push target must be a Cisco DUO menu number such as 1 or 2" -ForegroundColor Red
                    return
                }
                Save-VpnProfileCore -Name $active -Server $config.Server -Group $config.Group -Port $config.Port -Protocol $config.Protocol `
                    -Username $currentUsername -DuoMethod $config.DuoMethod -PushTo $targetNumber -PreservePassword | Out-Null
                Write-Host "[OK] DUO push target set to: $targetNumber ($scope)" -ForegroundColor Green
                Write-Host "     Optional; mainly for accounts with multiple DUO phone numbers." -ForegroundColor Gray
                Write-Host "     This is the Cisco DUO menu number (1/2/3...), not the phone suffix." -ForegroundColor Gray
                Write-Host "     If only one phone is enrolled, you can leave it blank." -ForegroundColor Gray
            }
            return
        }
        default {
            Write-Host "[!!] Unknown setting: $Key" -ForegroundColor Red
            Write-Host "     Valid keys: server, group, port, protocol, user, duo, push-target" -ForegroundColor Gray
            return
        }
    }
}

function Load-ActiveProfileConfig {
    $active = Get-ActiveProfile
    if (-not $active) { return $null }
    return Load-ProfileConfig -Name $active
}

function Load-ActiveProfileCredentials {
    $active = Get-ActiveProfile
    if (-not $active) { return $null }
    return Load-ProfileCredentials -Name $active
}

function Load-ProfileConfig {
    param([string]$Name)
    if (-not $Name) { return $null }
    $profileDir = Get-ProfileDir $Name
    if (-not (Test-Path "$profileDir\config.json")) { return $null }
    return Get-Content "$profileDir\config.json" -Raw | ConvertFrom-Json
}

function Load-ProfileCredentials {
    param([string]$Name)
    if (-not $Name) { return $null }
    $profileDir = Get-ProfileDir $Name
    if (-not (Test-Path "$profileDir\credentials.xml")) { return $null }
    $data = Get-Content "$profileDir\credentials.xml" -Raw | ConvertFrom-Json
    return @{
        Server   = $data.Server
        Username = $data.Username
        Password = (Decrypt-String $data.Password)
    }
}

# ============================================================
# 凭据管理 (DPAPI 加密) / Credential Management (DPAPI Encrypted)
# ============================================================
# 使用 Windows DPAPI 加密，仅当前 Windows 用户可解密
# 凭据文件: ~/.vpn-auto-connect/credentials.xml (实际是 JSON 格式)
# Uses Windows DPAPI encryption - only the current Windows user can decrypt

Add-Type -AssemblyName System.Security

function Encrypt-String {
    # DPAPI 加密字符串 / Encrypt string using DPAPI (CurrentUser scope)
    param([string]$PlainText)
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($PlainText)
    $encrypted = [System.Security.Cryptography.ProtectedData]::Protect(
        $bytes, $null, [System.Security.Cryptography.DataProtectionScope]::CurrentUser
    )
    return [Convert]::ToBase64String($encrypted)
}

function Decrypt-String {
    # DPAPI 解密字符串 / Decrypt DPAPI-encrypted string
    param([string]$EncryptedBase64)
    $encrypted = [Convert]::FromBase64String($EncryptedBase64)
    $bytes = [System.Security.Cryptography.ProtectedData]::Unprotect(
        $encrypted, $null, [System.Security.Cryptography.DataProtectionScope]::CurrentUser
    )
    return [System.Text.Encoding]::UTF8.GetString($bytes)
}

function Save-VpnCredentials {
    $config = Load-Config
    $server = $config.Server
    if (-not $server) {
        Write-Host "Examples: vpn.duke.edu, vpn.company.com, 10.0.0.1" -ForegroundColor Gray
        $server = Read-Host "Enter VPN server address"
        $group  = Read-Host "Enter VPN Group (leave blank to skip)"
        Save-Config -Server $server -Group $group
    }

    $username = Read-Host "Enter username"
    $securePassword = Read-Host "Enter password" -AsSecureString
    $BSTR = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($securePassword)
    $plainPassword = [System.Runtime.InteropServices.Marshal]::PtrToStringBSTR($BSTR)
    [System.Runtime.InteropServices.Marshal]::ZeroFreeBSTR($BSTR)

    $credObject = [PSCustomObject]@{
        Server   = $server
        Username = $username
        Password = (Encrypt-String $plainPassword)
    }
    $credObject | ConvertTo-Json | Set-Content $CredFile -Encoding UTF8

    Write-Host "[OK] Credentials saved to: $CredFile" -ForegroundColor Green
}

function Load-VpnCredentials {
    if (-not (Test-Path $CredFile)) {
        Write-Host "[!!] No saved credentials found. Run: .\vpn-auto-connect.ps1 -SaveCredentials" -ForegroundColor Red
        return $null
    }
    $data = Get-Content $CredFile -Raw | ConvertFrom-Json
    return @{
        Server   = $data.Server
        Username = $data.Username
        Password = (Decrypt-String $data.Password)
    }
}

# ============================================================
# TOTP 管理 (全自动 DUO 登录) / TOTP Management (full-auto DUO login)
# ============================================================
# TOTP 密钥文件: ~/.vpn-auto-connect/totp.xml (DPAPI 加密)
# 获取密钥方式: 用 qrgui 解码 DUO 二维码，复制 Secret 字段
# TOTP secret file: ~/.vpn-auto-connect/totp.xml (DPAPI encrypted)
# How to get: use qrgui to decode DUO QR code, copy the Secret field

function Save-TOTPSecret {
    Write-Host "=== Save DUO TOTP Secret ===" -ForegroundColor Yellow
    Write-Host "Hint: The TOTP secret is the 'secret' parameter in your DUO enrollment QR code URL" -ForegroundColor Gray
    Write-Host "      Format example: otpauth://totp/...?secret=ABCDEF123456" -ForegroundColor Gray
    Write-Host "      It should be Base32 (A-Z, 2-7), NOT a duo:// link" -ForegroundColor Gray
    $secret = Read-Host "Enter TOTP secret (Base32 format)"
    if (-not $secret) { return }

    # Validate Base32 format
    if ($secret -match "^duo://") {
        Write-Host "[!!] This is a DUO activation link, not a TOTP secret." -ForegroundColor Red
        Write-Host "     You need the 'secret=' parameter from the QR code URL." -ForegroundColor Red
        return
    }
    if ($secret -notmatch "^[A-Za-z2-7=]+$") {
        Write-Host "[!!] Invalid Base32 format. Expected A-Z and 2-7 only." -ForegroundColor Red
        return
    }

    [PSCustomObject]@{ Secret = (Encrypt-String $secret) } | ConvertTo-Json | Set-Content $TotpFile -Encoding UTF8

    Write-Host "[OK] TOTP secret saved (encrypted)" -ForegroundColor Green
}

function Get-TOTPCode {
    # Read TOTP from active profile first, fall back to global
    $active = Get-ActiveProfile
    $totpPath = $null
    if ($active) {
        $profileTotp = "$(Get-ProfileDir $active)\totp.xml"
        if (Test-Path $profileTotp) { $totpPath = $profileTotp }
    }
    if (-not $totpPath -and (Test-Path $TotpFile)) { $totpPath = $TotpFile }
    if (-not $totpPath) { return $null }

    $data = Get-Content $totpPath -Raw | ConvertFrom-Json
    $secret = (Decrypt-String $data.Secret)

    # Compute TOTP (RFC 6238)
    $epoch = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $counter = [math]::Floor($epoch / 30)

    # Base32 decode
    $base32Chars = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567"
    $secret = $secret.ToUpper().TrimEnd('=')
    $bits = ""
    foreach ($c in $secret.ToCharArray()) {
        $val = $base32Chars.IndexOf($c)
        if ($val -lt 0) { continue }
        $bits += [convert]::ToString($val, 2).PadLeft(5, '0')
    }
    $bytes = [byte[]]::new([math]::Floor($bits.Length / 8))
    for ($i = 0; $i -lt $bytes.Length; $i++) {
        $bytes[$i] = [convert]::ToByte($bits.Substring($i * 8, 8), 2)
    }

    # HMAC-SHA1
    $hmac = New-Object System.Security.Cryptography.HMACSHA1
    $hmac.Key = $bytes
    $counterBytes = [BitConverter]::GetBytes([int64]$counter)
    if ([BitConverter]::IsLittleEndian) { [Array]::Reverse($counterBytes) }
    $hash = $hmac.ComputeHash($counterBytes)

    $offset = $hash[$hash.Length - 1] -band 0x0F
    $code = (($hash[$offset] -band 0x7F) -shl 24) -bor
            (($hash[$offset + 1] -band 0xFF) -shl 16) -bor
            (($hash[$offset + 2] -band 0xFF) -shl 8) -bor
            ($hash[$offset + 3] -band 0xFF)

    return ($code % 1000000).ToString().PadLeft(6, '0')
}

# ============================================================
# VPN 操作 / VPN Operations
# ============================================================

# Processes that must not hold the VPN lock before vpncli connect (never kill vpnagent).
$script:CiscoVpnKillNames = @('csc_ui', 'vpnui', 'vpncli')

function Get-CiscoVpnBlockerProcesses {
    $ciscoDir = Split-Path $VpnCliPath -Parent
    $list = New-Object System.Collections.Generic.List[object]
    foreach ($p in Get-Process -ErrorAction SilentlyContinue) {
        if ($p.Name -eq 'vpnagent') { continue }
        if ($script:CiscoVpnKillNames -contains $p.Name) {
            $list.Add($p) | Out-Null
            continue
        }
        try {
            if ($p.Path -and $p.Path.StartsWith($ciscoDir, [StringComparison]::OrdinalIgnoreCase)) {
                if ($p.Name -ne 'vpnagent') { $list.Add($p) | Out-Null }
            }
        } catch { }
    }
    return $list
}

function Write-CiscoVpnBlockerReport {
    $blockers = Get-CiscoVpnBlockerProcesses
    if ($blockers.Count -eq 0) {
        Write-Host "[*] No GUI/vpncli blockers (vpnagent may still be running; that is OK)" -ForegroundColor Gray
        return
    }
    Write-Host "[*] Processes that block CLI connect (close these first):" -ForegroundColor Yellow
    foreach ($p in $blockers) {
        $path = try { $p.Path } catch { "" }
        $parentHint = ""
        try {
            $wmi = Get-CimInstance Win32_Process -Filter "ProcessId=$($p.Id)" -ErrorAction Stop
            $parent = Get-Process -Id $wmi.ParentProcessId -ErrorAction SilentlyContinue
            if ($parent) { $parentHint = "  parent: $($parent.ProcessName) (PID $($parent.Id))" }
        } catch { }
        Write-Host "     $($p.Name) (PID $($p.Id))$parentHint" -ForegroundColor Gray
        if ($path) { Write-Host "       $path" -ForegroundColor DarkGray }
    }
}

function Invoke-VpnCliDisconnectQuiet {
    if (-not (Test-Path $VpnCliPath)) { return }
    try {
        $result = Invoke-VpnCliCmdPipe -Steps @(
            @{ Line = 'disconnect'; DelayMs = 500 }
            @{ Line = 'exit'; DelayMs = 0 }
        ) -MaxWaitSeconds 15
        if ($env:VPN_DEBUG -eq '1') {
            $disconnectOutput = [string]$result.Output
            if ($disconnectOutput.Trim()) {
                Write-Host "--- vpncli disconnect output ---" -ForegroundColor DarkGray
                Write-Host $disconnectOutput -ForegroundColor DarkGray
            }
        }
    } catch { }
}

# Cisco GUI or another vpncli holds the VPN subsystem; CLI connect fails until they are closed.
function Stop-CiscoClientBlockers {
    $blockers = Get-CiscoVpnBlockerProcesses
    if ($blockers.Count -eq 0) {
        return $true
    }

    Write-Host "[..] Closing Cisco GUI / vpncli (required for CLI)..." -ForegroundColor Yellow
    Write-CiscoVpnBlockerReport

    $ciscoDir = Split-Path $VpnCliPath -Parent
    for ($round = 0; $round -lt 3; $round++) {
        foreach ($name in $script:CiscoVpnKillNames) {
            & taskkill.exe /IM "$name.exe" /F /T 2>$null | Out-Null
        }
        foreach ($p in Get-Process -Name 'vpncli','csc_ui','vpnui' -ErrorAction SilentlyContinue) {
            Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
        }
        foreach ($p in Get-Process -ErrorAction SilentlyContinue) {
            if ($p.Name -eq 'vpnagent') { continue }
            try {
                if ($p.Path -and $p.Path.StartsWith($ciscoDir, [StringComparison]::OrdinalIgnoreCase)) {
                    if ($script:CiscoVpnKillNames -contains $p.Name) {
                        Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
                    }
                }
            } catch { }
        }
        Start-Sleep -Seconds 2
        if (-not (Get-Process -Name 'vpncli','csc_ui','vpnui' -ErrorAction SilentlyContinue)) { break }
    }

  # Final sweep (do not spawn vpncli here — that leaves a blocker process)
    & taskkill.exe /IM vpncli.exe /F /T 2>$null | Out-Null
    Start-Sleep -Seconds 1

    $still = Get-CiscoVpnBlockerProcesses
    if ($still.Count -gt 0) {
        Write-Host "[!!] Cisco Secure Client is still using the VPN." -ForegroundColor Red
        Write-CiscoVpnBlockerReport
        foreach ($p in $still) {
            try {
                $wmi = Get-CimInstance Win32_Process -Filter "ProcessId=$($p.Id)" -ErrorAction Stop
                if ($wmi.ParentProcessId -ne $PID) {
                    Write-Host "     Close parent window or run: Stop-Process -Id $($wmi.ParentProcessId) -Force" -ForegroundColor Yellow
                }
            } catch { }
        }
        Write-Host "     Right-click the Cisco icon in the system tray -> Quit / Exit." -ForegroundColor Red
        return $false
    }
    return $true
}

function Test-VpnAgentRunning {
    $serviceCandidates = @()
    try {
        $serviceCandidates = @(Get-CimInstance Win32_Service -ErrorAction Stop | Where-Object {
            ($_.Name -match 'vpnagent') -or
            ($_.DisplayName -match 'Cisco.*VPN Agent|Cisco Secure Client.*VPN Agent|AnyConnect.*VPN Agent') -or
            ($_.PathName -match 'vpnagent(d)?\.exe')
        })
    } catch {
        $serviceCandidates = @()
    }

    if ($serviceCandidates.Count -gt 0) {
        $runningService = $serviceCandidates | Where-Object { $_.State -eq 'Running' } | Select-Object -First 1
        if ($runningService) {
            return $true
        }
        $serviceNames = ($serviceCandidates | ForEach-Object {
            if ($_.DisplayName) { $_.DisplayName } else { $_.Name }
        }) -join ', '
        Write-Host "[!!] Cisco vpnagent service is not running. Start it or reinstall Cisco Secure Client." -ForegroundColor Red
        if ($serviceNames) {
            Write-Host "     Detected agent service(s): $serviceNames" -ForegroundColor Yellow
        }
        return $false
    }

    if (Get-Process -Name 'vpnagent' -ErrorAction SilentlyContinue) {
        return $true
    }

    Write-Host "[*] Could not verify Cisco vpnagent service by name; continuing." -ForegroundColor DarkGray
    return $true
}

# vpn-status: only report connected when vpncli server matches a profile-configured URL
function Get-VpnStatus {
    if (Test-VpnConnectedForStatus) {
        $vpnAdapter = Get-VpnTunnelAddress
        $stats = Get-VpnSessionStats
        $server = Resolve-VpnStatusServer -Stats $stats
        if ($server) {
            Write-Host "[OK] VPN connected: $server" -ForegroundColor Green
        } else {
            Write-Host "[OK] VPN connected" -ForegroundColor Green
        }
        Show-VpnConnectionStatus -Stats $stats -Tunnel $vpnAdapter -Server $server
    } else {
        Write-Host "[!!] VPN not connected" -ForegroundColor Red
    }

    Write-Host ""
    Write-CiscoVpnBlockerReport
}

# vpn-connect helpers: group selection and DUO input
function Get-VpnGroupSelection {
    param(
        $Config,
        $Session = $null,
        [int]$MenuWaitSeconds = 1
    )

    $requestedGroup = if ($Config) { [string]$Config.Group } else { "" }
    if ($requestedGroup -match '^\s*\d+\s*$') {
        return [string]([int]($requestedGroup.Trim()))
    }

    $menuOptions = @()
    if ($Session) {
        $menuOptions = @(Wait-ForVpnGroupMenuOptions -Session $Session -WaitSeconds $MenuWaitSeconds)
    }

    if ($menuOptions.Count -gt 0) {
        if ($requestedGroup -eq "-Default-" -or [string]::IsNullOrWhiteSpace($requestedGroup)) {
            $defaultOption = $menuOptions | Where-Object {
                $_.ComparisonKey -eq "default" -or $_.Number -eq "0"
            } | Select-Object -First 1
            if ($defaultOption) { return $defaultOption.Number }
            return "0"
        }

        $targetKey = Get-VpnGroupComparisonKey -Name $requestedGroup
        $matchedOption = $menuOptions | Where-Object {
            $_.ComparisonKey -eq $targetKey
        } | Select-Object -First 1
        if ($matchedOption) { return $matchedOption.Number }

        Write-Host "[!!] Configured VPN group '$requestedGroup' was not found in the Cisco group menu." -ForegroundColor Red
        Write-VpnGroupOptions -Options $menuOptions
        throw "Configured VPN group '$requestedGroup' was not found in the Cisco group menu."
    }

    if ($requestedGroup -eq "Library Resources Only") { return "1" }
    if ($requestedGroup -eq "INTL-DUKE") { return "2" }
    if ($requestedGroup -eq "-Default-" -or [string]::IsNullOrWhiteSpace($requestedGroup)) { return "0" }

    throw "Could not resolve VPN group '$requestedGroup' to a Cisco menu number because no group menu options were detected."
}

function Get-VpnGroupComparisonKey {
    param([string]$Name)
    if (-not $Name) { return "" }
    $trimmed = $Name.Trim().ToLowerInvariant()
    return ($trimmed -replace '[\s_-]+', '')
}

function Get-VpnGroupMenuOptions {
    param([string]$Text)
    $options = @()
    if (-not $Text) { return $options }
    $normalized = $Text -replace "`r", ""
    $seenNumbers = @{}
    $patterns = @(
        '(?im)^\s*([0-9]+)\s*[-.):]\s*([^\n]+?)\s*$',
        '(?im)^\s*([0-9]+)\s+([^\n]+?)\s*$'
    )
    foreach ($pattern in $patterns) {
        foreach ($match in [regex]::Matches($normalized, $pattern)) {
            $number = $match.Groups[1].Value.Trim()
            $label = $match.Groups[2].Value.Trim()
            if (-not $number -or -not $label) { continue }
            if ($seenNumbers.ContainsKey($number)) { continue }
            if ($label -match '(?i)push|sms passcode|passcode|password|username|answer|approve|token') { continue }
            $options += [pscustomobject]@{
                Number        = $number
                Label         = $label
                ComparisonKey = (Get-VpnGroupComparisonKey -Name $label)
            }
            $seenNumbers[$number] = $true
        }
    }
    return $options
}

function Wait-ForVpnGroupMenuOptions {
    param(
        $Session,
        [int]$WaitSeconds = 1
    )
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    while ($sw.Elapsed.TotalSeconds -lt $WaitSeconds) {
        $text = Get-VpnSessionText -Session $Session
        $options = @(Get-VpnGroupMenuOptions -Text $text)
        if ($options.Count -gt 0) { return $options }
        Start-Sleep -Milliseconds 250
    }
    return @()
}

function Write-VpnGroupOptions {
    param($Options)
    if (-not $Options) { return }
    Write-Host "[*] Detected VPN group options:" -ForegroundColor Yellow
    foreach ($option in $Options) {
        Write-Host ("     [{0}] {1}" -f $option.Number, $option.Label) -ForegroundColor Gray
    }
}

function Get-DuoCliInput {
    param(
        [string]$EffectiveDuo,
        [string]$TotpCode
    )
    switch ($EffectiveDuo) {
        "passcode" { return $TotpCode }
        default { return "1" }
    }
}

function Test-SupportedDuoMethod {
    param([string]$Method)
    return $Method -in @("push", "passcode")
}

function Normalize-DuoPushTarget {
    param([string]$Value)
    if (-not $Value) { return "" }
    $digits = ($Value -replace '\D', '')
    if (-not $digits) { return "" }
    $normalized = [int]$digits
    if ($normalized -le 0) { return "" }
    return [string]$normalized
}

function Test-VpnDiagnosticVerboseConsole {
    return ($env:VPN_DEBUG -eq '1') -or ($VerbosePreference -eq 'Continue')
}

function Get-VpnDiagnosticLogDisplayPath {
    param([string]$LogPath)
    if (-not $LogPath) { return "" }
    if ($LogPath.StartsWith($ConfigDir, [System.StringComparison]::OrdinalIgnoreCase)) {
        return $LogPath.Replace($ConfigDir, '~/.vpn-auto-connect')
    }
    return $LogPath
}

function Initialize-VpnConnectDiagnosticLog {
    if (-not (Test-Path $VpnDiagnosticLogDir)) {
        New-Item -ItemType Directory -Path $VpnDiagnosticLogDir -Force | Out-Null
    }
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $script:VpnDiagnosticLogPath = Join-Path $VpnDiagnosticLogDir "connect-$stamp.log"
    $header = @(
        "=== VPN connect diagnostic log ===",
        "Started: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')",
        ""
    ) -join "`n"
    Set-Content -Path $script:VpnDiagnosticLogPath -Value $header -Encoding UTF8
}

function Write-VpnDiagnosticLogSection {
    param(
        [string]$Title,
        [string]$Body
    )
    if (-not $Body) { return }

    if (Test-VpnDiagnosticVerboseConsole) {
        Write-Host "--- $Title ---" -ForegroundColor DarkGray
        Write-Host $Body -ForegroundColor DarkGray
        return
    }

    if (-not $script:VpnDiagnosticLogPath) {
        Initialize-VpnConnectDiagnosticLog
    }
    Add-Content -Path $script:VpnDiagnosticLogPath -Value @("", "--- $Title ---", $Body, "") -Encoding UTF8
}

function Write-VpnDiagnosticLogHint {
    if (Test-VpnDiagnosticVerboseConsole) { return }
    if (-not $script:VpnDiagnosticLogPath) { return }
    $displayPath = Get-VpnDiagnosticLogDisplayPath -LogPath $script:VpnDiagnosticLogPath
    Write-Host "[..] Full diagnostics saved to: $displayPath" -ForegroundColor DarkGray
}

function Clear-VpnConnectDiagnosticLog {
    if ($script:VpnDiagnosticLogPath -and (Test-Path -LiteralPath $script:VpnDiagnosticLogPath)) {
        Remove-Item -LiteralPath $script:VpnDiagnosticLogPath -Force -ErrorAction SilentlyContinue
    }
    $script:VpnDiagnosticLogPath = $null
}

function Get-DuoPromptDiagnostics {
    param(
        [string]$Text,
        [int]$MaxLines = 12,
        [string[]]$MaskValues = @()
    )
    if (-not $Text) { return "" }

    $lines = [regex]::Split($Text, "\r?\n") | Where-Object { $_ -and $_.Trim() }
    if (-not $lines -or $lines.Count -eq 0) { return "" }

    $interesting = @()
    foreach ($line in $lines) {
        if ($line -match 'Push|Phone|Passcode|Duo|DUO|MFA|Answer|答：|Approve|Call|push to|phone call|certificate|banner') {
            $interesting += $line.Trim()
        }
    }

    if ($interesting.Count -eq 0) {
        $interesting = @($lines | Select-Object -Last $MaxLines)
    } elseif ($interesting.Count -gt $MaxLines) {
        $interesting = @($interesting | Select-Object -Last $MaxLines)
    }

    return (Protect-VpnDiagnosticText -Text ($interesting -join "`n") -MaskValues $MaskValues)
}

function Write-DuoPromptDiagnostics {
    param(
        [string]$Text,
        [string[]]$MaskValues = @()
    )
    $diag = Get-DuoPromptDiagnostics -Text $Text -MaskValues $MaskValues
    if (-not $diag) { return }
    Write-VpnDiagnosticLogSection -Title 'DUO prompt diagnostics' -Body $diag
}

function Get-VpnDiagnosticMaskValues {
    param(
        $Cred = $null,
        [string[]]$ExtraValues = @()
    )
    $values = @()
    if ($Cred) {
        if ($Cred.Username) { $values += [string]$Cred.Username }
        if ($Cred.Password) { $values += [string]$Cred.Password }
    }
    foreach ($value in @($ExtraValues)) {
        if ($value) { $values += [string]$value }
    }
    return @($values | Where-Object { $_ -and $_.Trim() } | Select-Object -Unique)
}

function Protect-VpnDiagnosticText {
    param(
        [string]$Text,
        [string[]]$MaskValues = @()
    )
    if (-not $Text) { return "" }

    $sanitized = [string]$Text
    foreach ($value in @($MaskValues)) {
        if (-not $value) { continue }
        $textValue = [string]$value
        if (-not $textValue.Trim()) { continue }
        $escaped = [regex]::Escape($textValue)
        $sanitized = [regex]::Replace(
            $sanitized,
            $escaped,
            '<masked>',
            [System.Text.RegularExpressions.RegexOptions]::IgnoreCase
        )
    }

    $fullWidthColon = [regex]::Escape([string][char]0xFF1A)
    $labelPattern = "(?im)^(\s*(?:username|user|password|passcode|otp|token|code)\s*(?::|$fullWidthColon)\s*)(.+)$"
    $sanitized = [regex]::Replace($sanitized, $labelPattern, '$1<masked>')
    $sanitized = [regex]::Replace(
        $sanitized,
        '(?<![A-Za-z0-9+/=_-])([A-Za-z0-9+/=_-]{24,})(?![A-Za-z0-9+/=_-])',
        '<masked-token>'
    )
    return $sanitized
}

function Get-RecentVpnMfaBuffer {
    param(
        [string]$Text,
        [int]$MaxLines = 0,
        [string[]]$MaskValues = @()
    )
    if (-not $Text) { return "" }

    if ($MaxLines -le 0) {
        $MaxLines = if ($env:VPN_DEBUG -eq '1') { 30 } else { 16 }
    }

    $lines = [regex]::Split($Text, "\r?\n") | Where-Object { $_ -ne $null -and $_.Trim() -ne "" }
    if (-not $lines -or $lines.Count -eq 0) { return "" }

    $recentLines = @($lines | Select-Object -Last $MaxLines)
    return (Protect-VpnDiagnosticText -Text ($recentLines -join "`n") -MaskValues $MaskValues)
}

function Write-RecentVpnMfaBuffer {
    param(
        [string]$Text,
        [int]$MaxLines = 0,
        [string[]]$MaskValues = @()
    )
    $recent = Get-RecentVpnMfaBuffer -Text $Text -MaxLines $MaxLines -MaskValues $MaskValues
    if (-not $recent) { return }
    Write-VpnDiagnosticLogSection -Title 'recent vpncli MFA buffer' -Body $recent
}

function Get-CiscoLogDiagnostics {
    param(
        [string[]]$SearchPaths = $CiscoVpnLogSearchPaths,
        [int]$MaxFiles = 3,
        [int]$TailLines = 12,
        [string[]]$MaskValues = @()
    )

    $keywordPattern = '(?i)(mfa|duo|push|auth|login|certificate|failure|success|phone)'
    $existingPaths = @($SearchPaths | Where-Object { $_ -and (Test-Path $_ -PathType Container) } | Select-Object -Unique)
    if (-not $existingPaths -or $existingPaths.Count -eq 0) {
        return [pscustomobject]@{
            Status      = 'not-found'
            SearchPaths = @($SearchPaths)
            Files       = @()
            Lines       = @('No Cisco text log paths found.')
        }
    }

    $allFiles = @()
    foreach ($path in $existingPaths) {
        $allFiles += Get-ChildItem -Path $path -File -Recurse -ErrorAction SilentlyContinue |
            Where-Object { $_.Extension -match '^\.(log|txt)$' }
    }

    $recentFiles = @($allFiles | Sort-Object LastWriteTime -Descending | Select-Object -First $MaxFiles)
    if (-not $recentFiles -or $recentFiles.Count -eq 0) {
        return [pscustomobject]@{
            Status      = 'no-files'
            SearchPaths = $existingPaths
            Files       = @()
            Lines       = @('Cisco log directories exist, but no recent .log/.txt files were found.')
        }
    }

    $lines = @()
    $foundKeyword = $false
    foreach ($file in $recentFiles) {
        $tail = @()
        try {
            $tail = @(Get-Content -Path $file.FullName -Tail $TailLines -ErrorAction Stop)
        } catch {
            $lines += ("{0} :: unreadable ({1})" -f $file.FullName, $_.Exception.Message)
            continue
        }

        $hits = @($tail | Where-Object { $_ -match $keywordPattern })
        if ($hits.Count -gt 0) {
            $foundKeyword = $true
            $lines += ("{0} :: matched MFA/auth keywords" -f $file.FullName)
            foreach ($hit in @($hits | Select-Object -Last ([Math]::Min($hits.Count, 8)))) {
                $lines += ("  {0}" -f $hit.Trim())
            }
        } else {
            $lines += ("{0} :: no obvious MFA keywords in last {1} lines" -f $file.FullName, $TailLines)
            foreach ($tailLine in $tail) {
                if ($tailLine -and $tailLine.Trim()) {
                    $lines += ("  {0}" -f $tailLine.Trim())
                }
            }
        }
    }

    return [pscustomobject]@{
        Status      = if ($foundKeyword) { 'hits' } else { 'tail' }
        SearchPaths = $existingPaths
        Files       = @($recentFiles | ForEach-Object {
            [pscustomobject]@{
                FullName      = $_.FullName
                LastWriteTime = $_.LastWriteTime
            }
        })
        Lines       = @((Protect-VpnDiagnosticText -Text ($lines -join "`n") -MaskValues $MaskValues) -split "\r?\n")
    }
}

function Write-CiscoLogDiagnostics {
    param(
        [string[]]$SearchPaths = $CiscoVpnLogSearchPaths,
        [string[]]$MaskValues = @(),
        [int]$MaxFiles = 3,
        [int]$TailLines = 12
    )
    $diag = Get-CiscoLogDiagnostics -SearchPaths $SearchPaths -MaskValues $MaskValues -MaxFiles $MaxFiles -TailLines $TailLines
    if (-not $diag) { return }

    $bodyLines = @()
    foreach ($path in @($diag.SearchPaths)) {
        if ($path) { $bodyLines += ("scan path: {0}" -f $path) }
    }
    foreach ($file in @($diag.Files)) {
        if ($file.FullName) {
            $bodyLines += ("recent file: {0} ({1:yyyy-MM-dd HH:mm:ss})" -f $file.FullName, $file.LastWriteTime)
        }
    }
    foreach ($line in @($diag.Lines)) {
        if ($line -and $line.Trim()) { $bodyLines += $line }
    }
    if ($bodyLines.Count -eq 0) { return }
    Write-VpnDiagnosticLogSection -Title 'Cisco log diagnostics' -Body ($bodyLines -join "`n")
}

function Get-VpnTunnelAddress {
    $ciscoAdapters = Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object {
        $_.Status -eq "Up" -and (
            $_.InterfaceDescription -match 'Cisco AnyConnect|Cisco Secure Client' -or
            $_.Name -match 'Cisco|AnyConnect'
        )
    }

    if ($ciscoAdapters) {
        $addr = $ciscoAdapters |
            Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
            Where-Object {
                $_.IPAddress -and
                $_.IPAddress -notmatch '^169\.254\.' -and
                $_.IPAddress -notmatch '^127\.'
            } |
            Select-Object -First 1
        if ($addr) { return $addr }
    }

    return Get-NetAdapter -ErrorAction SilentlyContinue |
        Where-Object { $_.Status -eq "Up" } |
        Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Where-Object {
            $_.IPAddress -match '^10\.' -and
            $_.IPAddress -notmatch '^169\.254\.'
        } |
        Select-Object -First 1
}

function Convert-VpnSessionHmsToSeconds {
    param([string]$Value)
    if (-not $Value) { return $null }
    if ($Value -match '(?:(\d+)\s+days?,?\s*)?(\d{1,2}):(\d{2}):(\d{2})') {
        $days = if ($Matches[1]) { [int]$Matches[1] } else { 0 }
        $hours = [int]$Matches[2]
        $minutes = [int]$Matches[3]
        $seconds = [int]$Matches[4]
        return ($days * 86400) + ($hours * 3600) + ($minutes * 60) + $seconds
    }
    return $null
}

function Set-VpnSessionTimingCap {
    param([hashtable]$Timing)
    if (-not $Timing) { return }
    $durationSeconds = Convert-VpnSessionHmsToSeconds -Value $Timing.Duration
    if ($null -eq $durationSeconds) { return }
    $durationSeconds = [Math]::Min([Math]::Max(0, $durationSeconds), $VpnSessionLimitSeconds)
    $durationSpan = [TimeSpan]::FromSeconds($durationSeconds)
    $remainingSpan = [TimeSpan]::FromSeconds([Math]::Max(0, $VpnSessionLimitSeconds - $durationSeconds))
    $Timing.Duration = Format-VpnSessionTimeSpan -TimeSpan $durationSpan
    $Timing.Remaining = Format-VpnSessionTimeSpan -TimeSpan $remainingSpan
}

function Format-VpnSessionTimeSpan {
    param([TimeSpan]$TimeSpan)
    $seconds = [Math]::Min([int][Math]::Floor($TimeSpan.TotalSeconds), $VpnSessionLimitSeconds)
    if ($seconds -lt 0) { $seconds = 0 }
    $capped = [TimeSpan]::FromSeconds($seconds)
    return "{0}:{1:00}:{2:00}" -f [int][Math]::Floor($capped.TotalHours), $capped.Minutes, $capped.Seconds
}

function Get-VpnSessionStatLine {
    param(
        [string]$Output,
        [string[]]$Patterns
    )
    foreach ($pattern in $Patterns) {
        $match = [regex]::Match($Output, $pattern, [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
        if ($match.Success) {
            return $match.Groups[1].Value.Trim()
        }
    }
    return ""
}

function Get-VpnSessionStats {
    $timing = @{
        Duration = ""
        Remaining = ""
        State = ""
        Server = ""
        ClientIP = ""
    }

    $latestStateFile = $CiscoVpnStateFiles |
        Where-Object { Test-Path $_ } |
        Get-Item -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending |
        Select-Object -First 1

    if ($latestStateFile) {
        $durationSpan = (Get-Date) - $latestStateFile.LastWriteTime
        if ($durationSpan.TotalSeconds -lt 0) {
            $durationSpan = [TimeSpan]::Zero
        }
        $durationSeconds = [Math]::Min([int][Math]::Floor($durationSpan.TotalSeconds), $VpnSessionLimitSeconds)
        $durationSpan = [TimeSpan]::FromSeconds($durationSeconds)
        $remainingSpan = [TimeSpan]::FromSeconds([Math]::Max(0, $VpnSessionLimitSeconds - $durationSeconds))
        $timing.Duration = Format-VpnSessionTimeSpan -TimeSpan $durationSpan
        $timing.Remaining = Format-VpnSessionTimeSpan -TimeSpan $remainingSpan
    }

    if (-not (Test-Path $VpnCliPath)) {
        return $timing
    }

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $VpnCliPath
    $psi.Arguments = "-s"
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true

    $proc = $null
    try {
        $proc = [System.Diagnostics.Process]::Start($psi)
        $stdout = $null
        $stderr = $null
        $proc.StandardInput.WriteLine("stats")
        $proc.StandardInput.WriteLine("exit")
        $proc.StandardInput.Flush()
        try { $proc.StandardInput.Close() } catch { }
        if (-not $proc.WaitForExit(5000)) {
            try { $proc.Kill() } catch { }
            try { [void]$proc.WaitForExit(2000) } catch { }
        }
        $stdout = Read-VpnCliProcessStreamBounded -Reader $proc.StandardOutput -MaxMs 1500
        $stderr = Read-VpnCliProcessStreamBounded -Reader $proc.StandardError -MaxMs 1500
        $output = "$stdout`n$stderr"

        $stats = @{
            Duration = Get-VpnSessionStatLine -Output $output -Patterns @(
                '持续时间：\s*([0-9:]+)',
                'Duration:\s*([0-9:]+)'
            )
            Remaining = Get-VpnSessionStatLine -Output $output -Patterns @(
                '剩余会话时间：\s*(.+)',
                '剩余时间：\s*(.+)',
                '剩余时长：\s*(.+)',
                '时间剩余：\s*(.+)',
                '时长剩余：\s*(.+)',
                'Remaining Session Time:\s*(.+)',
                'Remaining Time:\s*(.+)',
                'Session Time Remaining:\s*(.+)',
                'Time Remaining:\s*(.+)'
            )
            State = Get-VpnSessionStatLine -Output $output -Patterns @(
                '连接状态：\s*(.+)',
                'Connection State:\s*(.+)',
                '>>\s*state:\s*(.+)'
            )
            Server = Get-VpnSessionStatLine -Output $output -Patterns @(
                'Server Address：\s*(.+)',
                'Server Address:\s*(.+)'
            )
            ClientIP = Get-VpnSessionStatLine -Output $output -Patterns @(
                '客户端地址 \(IPv4\)：\s*(.+)',
                'Client Address \(IPv4\):\s*(.+)'
            )
        }

        foreach ($key in $stats.Keys) {
            if ($stats[$key]) {
                $timing[$key] = $stats[$key]
            }
        }
    } catch {
    } finally {
        if ($proc) {
            try { $proc.Dispose() } catch { }
        }
    }

    Set-VpnSessionTimingCap -Timing $timing
    return $timing
}

function Get-VpnServerHost {
    param([string]$Server)
    if ([string]::IsNullOrWhiteSpace($Server)) { return "" }
    $value = $Server.Trim()
    if ($value -match '^(?:https?://)?([^:/\s]+)') {
        return $Matches[1].ToLowerInvariant()
    }
    return $value.ToLowerInvariant()
}

function Get-ConfiguredProfileServers {
    $hosts = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach ($profileName in @(Get-ProfilesIndex)) {
        $config = Load-ProfileConfig -Name $profileName
        if ($config -and $config.Server) {
            $serverHost = Get-VpnServerHost -Server ([string]$config.Server)
            if ($serverHost) { [void]$hosts.Add($serverHost) }
        }
    }
    return @($hosts)
}

function Test-VpnServerMatchesConfiguredProfile {
    param([string]$Server)
    $serverHost = Get-VpnServerHost -Server $Server
    if (-not $serverHost) { return $false }
    return ($serverHost -in (Get-ConfiguredProfileServers))
}

function Test-VpnConnectedForStatus {
    $stats = Get-VpnSessionStats
    $resolvedServer = ""
    if ($stats -and $stats.Server -and [string]$stats.Server -notmatch '^\s*不可用\s*$') {
        $resolvedServer = [string]$stats.Server
    }
    $vpnAdapter = Get-VpnTunnelAddress
    if ($resolvedServer -and (Test-VpnServerMatchesConfiguredProfile -Server $resolvedServer)) {
        if ($vpnAdapter) { return $true }
        if ($stats.State -match '(^|[^A-Za-z])(Connected|Established)($|[^A-Za-z])|已连接|已連線') { return $true }
        if ($stats.ClientIP -and $stats.ClientIP -notmatch '^0\.0\.0\.0\s*$|^\s*$') { return $true }
        return $false
    }

    $fallbackServer = Get-VpnStatusFallbackServer
    if ($vpnAdapter -and $fallbackServer -and (Test-VpnServerMatchesConfiguredProfile -Server $fallbackServer)) {
        return $true
    }

    return $false
}

function Get-VpnStatusFallbackServer {
    param(
        [string]$ProfileName = "",
        [string]$PresetName = ""
    )

    if ($PresetName) {
        $presetServer = Get-PresetProfileServer -Name $PresetName
        if ($presetServer) { return $presetServer }
    }

    $targetProfile = $ProfileName
    if (-not $targetProfile -and (Test-Path $ActiveProfileFile)) {
        try {
            $targetProfile = (Get-Content $ActiveProfileFile -Raw).Trim()
        } catch {
            $targetProfile = ""
        }
    }

    if ($targetProfile) {
        $profileConfig = Load-ProfileConfig -Name $targetProfile
        if ($profileConfig -and $profileConfig.Server) {
            return [string]$profileConfig.Server
        }
    }

    $legacyConfig = Load-Config
    if ($legacyConfig -and $legacyConfig.Server) {
        return [string]$legacyConfig.Server
    }

    return ""
}

function Resolve-VpnStatusServer {
    param(
        $Stats = $null,
        [string]$FallbackServer = "",
        [string]$ProfileName = "",
        [string]$PresetName = ""
    )

    if ($Stats -and $Stats.Server) {
        $statsServer = [string]$Stats.Server
        if (
            -not [string]::IsNullOrWhiteSpace($statsServer) -and
            $statsServer -notmatch '^\s*不可用\s*$' -and
            (Test-VpnServerMatchesConfiguredProfile -Server $statsServer)
        ) {
            return $statsServer.Trim()
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($FallbackServer)) {
        return $FallbackServer.Trim()
    }

    return (Get-VpnStatusFallbackServer -ProfileName $ProfileName -PresetName $PresetName)
}

function Show-VpnConnectionStatus {
    param(
        $Stats = $null,
        $Tunnel = $null,
        [string]$Server = ""
    )

    $vpnAdapter = if ($Tunnel) { $Tunnel } else { Get-VpnTunnelAddress }
    $stats = if ($Stats) { $Stats } else { Get-VpnSessionStats }
    $displayState = Resolve-VpnDisplayState -Stats $stats -Tunnel $vpnAdapter

    if ($vpnAdapter) {
        Write-Host "     IP: $($vpnAdapter.IPAddress)" -ForegroundColor Gray
        if ($vpnAdapter.InterfaceAlias) {
            Write-Host "     Adapter: $($vpnAdapter.InterfaceAlias)" -ForegroundColor Gray
        }
    } elseif ($stats.ClientIP) {
        Write-Host "     IP: $($stats.ClientIP)" -ForegroundColor Gray
    }
    $resolvedServer = Resolve-VpnStatusServer -Stats $stats -FallbackServer $Server
    if ($resolvedServer) {
        Write-Host "     Server: $resolvedServer" -ForegroundColor Gray
    }
    if ($stats.Duration) {
        Write-Host "     Duration: $($stats.Duration)" -ForegroundColor Gray
    }
    if ($stats.Remaining) {
        Write-Host "     Remaining: $($stats.Remaining)" -ForegroundColor Gray
    }
    if ($displayState) {
        Write-Host "     Connection State: $displayState" -ForegroundColor Gray
    }
}

function Resolve-VpnDisplayState {
    param(
        $Stats,
        $Tunnel = $null
    )

    $state = ""
    if ($Stats -and $Stats.State) {
        $state = [string]$Stats.State
    }
    if ($state -and $state -notmatch '^\s*Unknown\s*$') {
        return $state
    }

    $hasClientIp = $Stats -and $Stats.ClientIP -and $Stats.ClientIP -notmatch '^0\.0\.0\.0\s*$|^\s*$'
    if ($Tunnel -or $hasClientIp) {
        return "Connected"
    }
    return $state
}

function Test-VpnSessionConnected {
    $stats = Get-VpnSessionStats
    if (-not $stats) { return $false }

    if ($stats.State -match "(^|[^A-Za-z])(Connected|Established)($|[^A-Za-z])|已连接|已連線") {
        return $true
    }
    if ($stats.ClientIP -and $stats.ClientIP -notmatch "^0\.0\.0\.0\s*$|^\s*$") {
        return $true
    }
    return $false
}

function Test-VpnConnectedByIp {
    if (Get-VpnTunnelAddress) { return $true }
    return (Test-VpnSessionConnected)
}

function Get-VpnTunnelDiagnosticsText {
    param(
        $Session = $null,
        $CiscoAdapters = $null,
        $CiscoAddresses = $null,
        $TenAddresses = $null
    )

    $lines = @()
    $proc = $null
    if ($Session -and $Session.Process) { $proc = $Session.Process }
    if ($proc) {
        if ($proc.HasExited) {
            $lines += "vpncli: exited (PID $($proc.Id), exit $($proc.ExitCode))"
        } else {
            $lines += "vpncli: running (PID $($proc.Id))"
        }
    } else {
        $lines += 'vpncli: unavailable'
    }

    if ($null -eq $CiscoAdapters) {
        $CiscoAdapters = Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object {
            $_.InterfaceDescription -match 'Cisco AnyConnect|Cisco Secure Client' -or
            $_.Name -match 'Cisco|AnyConnect'
        }
    }
    if ($null -eq $CiscoAddresses) {
        $CiscoAddresses = @()
        foreach ($adapter in @($CiscoAdapters)) {
            if ($adapter.ifIndex) {
                $CiscoAddresses += Get-NetIPAddress -AddressFamily IPv4 -InterfaceIndex $adapter.ifIndex -ErrorAction SilentlyContinue |
                    Where-Object {
                        $_.IPAddress -and
                        $_.IPAddress -notmatch '^169\.254\.' -and
                        $_.IPAddress -notmatch '^127\.'
                    }
            }
        }
    }
    if ($null -eq $TenAddresses) {
        $TenAddresses = Get-NetAdapter -ErrorAction SilentlyContinue |
            Where-Object { $_.Status -eq "Up" } |
            Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
            Where-Object { $_.IPAddress -match '^10\.' -and $_.IPAddress -notmatch '^169\.254\.' }
    }

    if ($CiscoAdapters) {
        foreach ($adapter in @($CiscoAdapters)) {
            $lines += "Cisco adapter: $($adapter.Name) | $($adapter.Status) | $($adapter.InterfaceDescription)"
        }
    } else {
        $lines += 'Cisco adapter: not found'
    }

    if ($CiscoAddresses) {
        foreach ($addr in @($CiscoAddresses)) {
            $lines += "Cisco IPv4: $($addr.IPAddress)"
        }
    } else {
        $lines += 'Cisco IPv4: none'
    }

    if ($TenAddresses) {
        foreach ($addr in @($TenAddresses)) {
            $lines += "10.x IPv4: $($addr.IPAddress)"
        }
    } else {
        $lines += '10.x IPv4: none'
    }

    return ($lines -join "`n")
}

function Write-VpnTunnelDiagnostics {
    param(
        $Session = $null,
        $CiscoAdapters = $null,
        $CiscoAddresses = $null,
        $TenAddresses = $null
    )
    $body = Get-VpnTunnelDiagnosticsText -Session $Session -CiscoAdapters $CiscoAdapters -CiscoAddresses $CiscoAddresses -TenAddresses $TenAddresses
    Write-VpnDiagnosticLogSection -Title 'VPN tunnel diagnostics' -Body $body
}

function Get-VpnCliBufferText {
    param([System.Text.StringBuilder]$Buffer, $SyncRoot)
    [System.Threading.Monitor]::Enter($SyncRoot)
    try { return $Buffer.ToString() } finally { [System.Threading.Monitor]::Exit($SyncRoot) }
}

function Write-VpnCliTail {
    param([string]$Output, [switch]$Force)
    if (-not $Output) { return }
    if (-not $Force -and (Test-VpnDiagnosticVerboseConsole)) { return }
    Write-VpnDiagnosticLogSection -Title 'vpncli output' -Body $Output
}

function Test-VpnCliAuthFailed {
    param([string]$Text)
    if ($Text -match '答：\s*\n\s*>>\s*登录失败') {
        return $true
    }
    return $Text -match '登录失败|Login denied|Authentication failed|[Aa]ccess denied|invalid credentials'
}

function Wait-ForVpnPrompt {
    param(
        [System.Text.StringBuilder]$Buffer,
        $SyncRoot,
        [string]$Pattern,
        [int]$TimeoutSeconds = 30,
        [switch]$Optional
    )
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    while ($sw.Elapsed.TotalSeconds -lt $TimeoutSeconds) {
        $text = Get-VpnCliBufferText -Buffer $Buffer -SyncRoot $SyncRoot
        if ($text -match $Pattern) { return $true }
        Start-Sleep -Milliseconds 200
    }
    if ($Optional) { return $false }
    Write-Host "[!!] Timeout waiting for vpncli prompt (pattern: $Pattern)" -ForegroundColor Red
    if ($text) { Write-Host $text -ForegroundColor DarkGray }
    return $false
}

function Send-VpnCliLine {
    param(
        [System.Diagnostics.Process]$Process,
        [string]$Line,
        $Session = $null,
        [string]$StepLabel = ""
    )
    if ($Process.HasExited) {
        $tail = ""
        if ($Session -and $Session.Buffer) { $tail = $Session.Buffer.ToString() }
        $label = if ($StepLabel) { " ($StepLabel)" } else { "" }
        throw "vpncli exited before stdin write$label (exit $($Process.ExitCode)).`n$tail"
    }
    try {
        $Process.StandardInput.WriteLine($Line)
        $Process.StandardInput.Flush()
    } catch {
        $tail = ""
        if ($Session -and $Session.Buffer) { $tail = $Session.Buffer.ToString() }
        $stepSuffix = if ($StepLabel) { " ($StepLabel)" } else { "" }
        throw "stdin write failed${stepSuffix}: $_`n$tail"
    }
}

function Send-VpnCliLineIfAlive {
    param(
        [System.Diagnostics.Process]$Process,
        [string]$Line,
        $Session = $null,
        [string]$StepLabel = ""
    )
    if ($Process.HasExited) { return $false }
    try {
        Send-VpnCliLine -Process $Process -Line $Line -Session $Session -StepLabel $StepLabel
        return $true
    } catch {
        return $false
    }
}

function Add-VpnCmdPipeDelay {
    param(
        [System.Collections.Generic.List[string]]$Parts,
        [int]$DelayMs
    )
    if ($DelayMs -le 0) { return }
    if ($DelayMs -lt 1000) {
        [void]$Parts.Add("ping 127.0.0.1 -n 1 -w $DelayMs >nul")
        return
    }
    $pingCount = [Math]::Max(2, [int][Math]::Ceiling($DelayMs / 1000.0) + 1)
    [void]$Parts.Add("ping 127.0.0.1 -n $pingCount >nul")
}

function Add-VpnCmdPipeWaitForMfaFlag {
    param(
        [System.Collections.Generic.List[string]]$Parts,
        [string]$FlagPath,
        [int]$PollMs = 200,
        [int]$MaxWaitMs = 15000
    )
    $label = 'mfa' + ([Guid]::NewGuid().ToString('n').Substring(0, 8))
    $maxTicks = [Math]::Max(1, [int][Math]::Ceiling($MaxWaitMs / [double]$PollMs))
    [void]$Parts.Add('setlocal EnableDelayedExpansion')
    [void]$Parts.Add('set MFA_TICKS=0')
    [void]$Parts.Add(":wait_${label}")
    [void]$Parts.Add("if exist `"$FlagPath`" goto after_${label}")
    [void]$Parts.Add("ping 127.0.0.1 -n 1 -w $PollMs >nul")
    [void]$Parts.Add('set /a MFA_TICKS+=1')
    [void]$Parts.Add("if !MFA_TICKS! GEQ $maxTicks goto after_${label}")
    [void]$Parts.Add("goto wait_${label}")
    [void]$Parts.Add(":after_${label}")
}

function Test-VpnCliOutputHasMfaMenu {
    param([string]$Text)
    if (-not $Text) { return $false }
    if ($Text -match '(?is)(duo|push|passcode|phone call|second factor|双因素|第二因子|multi-factor|MFA)') {
        if ($Text -match '(?im)(Answer|答：|\d+\)\s*.*push|\d+\)\s*.*Duo|\d+\)\s*.*Passcode)') {
            return $true
        }
    }
    return $Text -match '(?im)^\s*\d+\)\s*.*push'
}

function New-VpnCliCmdPipeRunner {
    param(
        [array]$Steps,
        [string]$CliPath,
        [int]$InitialDelayMs = 0
    )
    $tempDir = Join-Path ([System.IO.Path]::GetTempPath()) ("vpn-auto-connect-" + [Guid]::NewGuid().ToString('n'))
    New-Item -ItemType Directory -Path $tempDir -Force | Out-Null
    $cmdPath = Join-Path $tempDir 'run.cmd'
    $parts = New-Object 'System.Collections.Generic.List[string]'
    [void]$parts.Add('@echo off')
    Add-VpnCmdPipeDelay -Parts $parts -DelayMs $InitialDelayMs
    [void]$parts.Add('(')
    $mfaFlagPath = Join-Path $tempDir 'step-mfa.flag'
    for ($i = 0; $i -lt $Steps.Count; $i++) {
        $step = $Steps[$i]
        $lineText = if ($null -ne $step.Line) { [string]$step.Line } else { "" }
        if ($lineText -ne "") {
            $lineFile = Join-Path $tempDir ("line{0}.txt" -f $i)
            [System.IO.File]::WriteAllText($lineFile, $lineText + "`r`n", (New-Object System.Text.UTF8Encoding $false))
            [void]$parts.Add(('type "{0}"' -f $lineFile))
        }
        if ($step.WaitForMfaMenu) {
            Add-VpnCmdPipeWaitForMfaFlag -Parts $parts -FlagPath $mfaFlagPath
        } else {
            Add-VpnCmdPipeDelay -Parts $parts -DelayMs ([int]$step.DelayMs)
        }
    }
    [void]$parts.Add((') | "{0}" -s' -f $CliPath))
    [System.IO.File]::WriteAllText($cmdPath, ($parts -join "`r`n"), (New-Object System.Text.UTF8Encoding $false))
    return @{ CmdPath = $cmdPath; TempDir = $tempDir; MfaFlagPath = $mfaFlagPath }
}

function Write-VpnCliStreamSecretFile {
    param([string]$Path, [string]$Value)
    [System.IO.File]::WriteAllText($Path, $Value, (New-Object System.Text.UTF8Encoding $false))
}

function New-VpnCliStreamRunner {
    param(
        [string]$ConnectAddr,
        [string]$GroupSel,
        [string]$Username,
        [string]$Password,
        [string]$DuoInput,
        [string]$EffectiveDuo,
        [string]$CliPath
    )
    $tempDir = Join-Path ([System.IO.Path]::GetTempPath()) ("vpn-auto-connect-" + [Guid]::NewGuid().ToString('n'))
    New-Item -ItemType Directory -Path $tempDir -Force | Out-Null

    Write-VpnCliStreamSecretFile -Path (Join-Path $tempDir 'connect.txt') -Value $ConnectAddr
    Write-VpnCliStreamSecretFile -Path (Join-Path $tempDir 'group.txt') -Value $GroupSel
    Write-VpnCliStreamSecretFile -Path (Join-Path $tempDir 'user.txt') -Value $Username
    Write-VpnCliStreamSecretFile -Path (Join-Path $tempDir 'pass.txt') -Value $Password
    Write-VpnCliStreamSecretFile -Path (Join-Path $tempDir 'duo.txt') -Value $DuoInput

    $mfaFlagPath = Join-Path $tempDir 'step-mfa.flag'
    $tunnelFlagPath = Join-Path $tempDir 'tunnel-ready.flag'
    $progressFilePath = Join-Path $tempDir 'step-progress.txt'
    $duoWaitMs = 50000
    $bannerRetries = if ($EffectiveDuo -eq 'passcode') { 3 } else { 5 }

    $writerPath = Join-Path $tempDir 'writer.ps1'
    $writerContent = @"
`$ErrorActionPreference = 'Stop'
function Read-VpnCliValue([string]`$Path) {
    return [System.IO.File]::ReadAllText(`$Path).TrimEnd([char]13, [char]10)
}
function Write-VpnCliLine([string]`$Line) {
    `$temp = Join-Path `$dir (".emit-" + [guid]::NewGuid().ToString('n') + '.txt')
    [System.IO.File]::WriteAllText(`$temp, `$Line + "`r`n", (New-Object System.Text.ASCIIEncoding))
    cmd /c "type `"`$temp`""
    Remove-Item -LiteralPath `$temp -Force -ErrorAction SilentlyContinue
}
function Wait-ForFlag([string]`$Path, [int]`$MaxMs, [int]`$PollMs) {
    `$sw = [System.Diagnostics.Stopwatch]::StartNew()
    while (`$sw.ElapsedMilliseconds -lt `$MaxMs) {
        if (Test-Path -LiteralPath `$Path) { return `$true }
        Start-Sleep -Milliseconds `$PollMs
    }
    return (Test-Path -LiteralPath `$Path)
}
function Write-StepProgress([string]`$Msg) {
    Add-Content -LiteralPath (Join-Path `$dir 'step-progress.txt') -Value `$Msg -Encoding ASCII
}
`$dir = Split-Path -Parent `$MyInvocation.MyCommand.Path
`$mfaFlag = '$($mfaFlagPath -replace "'", "''")'
`$tunnelFlag = '$($tunnelFlagPath -replace "'", "''")'
Write-StepProgress '[1/6] Connecting to server...'
Write-VpnCliLine ('connect ' + (Read-VpnCliValue (Join-Path `$dir 'connect.txt')))
Start-Sleep -Milliseconds 1500
Write-StepProgress '[2/6] Selecting group...'
Write-VpnCliLine (Read-VpnCliValue (Join-Path `$dir 'group.txt'))
Start-Sleep -Milliseconds 500
Write-StepProgress '[3/6] Sending username...'
Write-VpnCliLine (Read-VpnCliValue (Join-Path `$dir 'user.txt'))
Start-Sleep -Milliseconds 500
Write-StepProgress '[4/6] Sending password...'
Write-VpnCliLine (Read-VpnCliValue (Join-Path `$dir 'pass.txt'))
Write-StepProgress '[5/6] Waiting for MFA menu...'
[void](Wait-ForFlag -Path `$mfaFlag -MaxMs 15000 -PollMs 200)
Write-StepProgress '[5/6] Sending DUO option...'
Write-VpnCliLine (Read-VpnCliValue (Join-Path `$dir 'duo.txt'))
Write-StepProgress '[>>] Waiting for DUO approval...'
[void](Wait-ForFlag -Path `$tunnelFlag -MaxMs $duoWaitMs -PollMs 300)
if (-not (Test-Path -LiteralPath `$tunnelFlag)) {
    Write-StepProgress '[6/6] Accepting banner/certificate...'
    for (`$i = 0; `$i -lt $bannerRetries; `$i++) {
        Write-VpnCliLine 'y'
        Start-Sleep -Seconds 1
        if (Test-Path -LiteralPath `$tunnelFlag) { break }
    }
}
Write-VpnCliLine 'exit'
"@
    [System.IO.File]::WriteAllText($writerPath, $writerContent, (New-Object System.Text.UTF8Encoding $false))

    $runPath = Join-Path $tempDir 'run.cmd'
    $runContent = ('@echo off' + "`r`n" +
        'powershell -NoProfile -ExecutionPolicy Bypass -File "' + $writerPath + '" | "' + $CliPath + '" -s')
    [System.IO.File]::WriteAllText($runPath, $runContent, (New-Object System.Text.UTF8Encoding $false))

    return @{
        CmdPath          = $runPath
        TempDir          = $tempDir
        MfaFlagPath      = $mfaFlagPath
        TunnelFlagPath   = $tunnelFlagPath
        ProgressFilePath = $progressFilePath
    }
}

function Read-VpnCliProcessStreamBounded {
    param(
        [System.IO.StreamReader]$Reader,
        [int]$MaxMs = 2000
    )
    if (-not $Reader) { return "" }
    # Set ReadTimeout on the underlying stream so Peek() throws TimeoutException
    # instead of blocking indefinitely when the pipe is open but idle.
    try { $Reader.BaseStream.ReadTimeout = $MaxMs } catch { }
    $buffer = New-Object System.Text.StringBuilder
    $sync = New-Object object
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt $MaxMs) {
        [void](Read-VpnCliRunnerStreamChunk -Reader $Reader -Buffer $buffer -SyncRoot $sync)
        try {
            if ($Reader.Peek() -lt 0) { break }
        } catch { break }
        Start-Sleep -Milliseconds 50
    }
    return (Get-VpnCliRunnerStreamText -Buffer $buffer -SyncRoot $sync)
}

function Read-VpnCliRunnerStreamChunk {
    param(
        [System.IO.StreamReader]$Reader,
        [System.Text.StringBuilder]$Buffer,
        $SyncRoot,
        [int]$ReadTimeoutMs = 50
    )
    if (-not $Reader) { return $false }
    $readAny = $false
    try {
        # Peek() blocks forever on idle redirected pipes unless ReadTimeout is set.
        try { $Reader.BaseStream.ReadTimeout = $ReadTimeoutMs } catch { }
        $charBuffer = New-Object char[] 4096
        while ($true) {
            try {
                if ($Reader.Peek() -lt 0) { break }
            } catch { break }
            $count = $Reader.Read($charBuffer, 0, $charBuffer.Length)
            if ($count -le 0) { break }
            $chunk = New-Object string $charBuffer, 0, $count
            [System.Threading.Monitor]::Enter($SyncRoot)
            try { [void]$Buffer.Append($chunk) } finally { [System.Threading.Monitor]::Exit($SyncRoot) }
            $readAny = $true
        }
    } catch { }
    return $readAny
}

function Get-VpnCliRunnerStreamText {
    param(
        [System.Text.StringBuilder]$Buffer,
        $SyncRoot
    )
    [System.Threading.Monitor]::Enter($SyncRoot)
    try { return $Buffer.ToString() } finally { [System.Threading.Monitor]::Exit($SyncRoot) }
}

function Stop-VpnCliRunnerProcessTree {
    param($Process)
    & taskkill.exe /IM vpncli.exe /F /T 2>$null | Out-Null
    if (-not $Process -or $Process.HasExited) { return }
    & taskkill.exe /PID $Process.Id /T /F 2>$null | Out-Null
    try { [void]$Process.WaitForExit(3000) } catch { }
}

function Invoke-VpnCliRunnerCmd {
    param(
        $Runner,
        [bool]$ShowOutput = $false,
        [int]$PollTunnelMs = 0,
        [int]$MaxWaitSeconds = 600,
        [string]$CliPath = $VpnCliPath,
        [scriptblock]$StepCallback = $null
    )
    $proc = $null
    try {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = 'cmd.exe'
        $psi.Arguments = '/c "' + $Runner.CmdPath + '"'
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $psi.WorkingDirectory = Split-Path $CliPath -Parent
        $proc = [System.Diagnostics.Process]::Start($psi)

        $stdoutBuffer = New-Object System.Text.StringBuilder
        $stderrBuffer = New-Object System.Text.StringBuilder
        $stdoutSync = New-Object object
        $stderrSync = New-Object object
        $mfaFlagPath = if ($Runner.MfaFlagPath) { [string]$Runner.MfaFlagPath } else { "" }
        $tunnelFlagPath = if ($Runner.TunnelFlagPath) { [string]$Runner.TunnelFlagPath } else { "" }
        $progressFilePath = if ($Runner.ProgressFilePath) { [string]$Runner.ProgressFilePath } else { "" }
        $mfaFlagWritten = $false
        $tunnelFlagWritten = $false
        $forceStopped = $false
        $lastProgressLine = 0

        # Background readers avoid Peek() blocking the poll loop and starving the pipe.
        $stdoutTask = [System.Threading.Tasks.Task]::Run([Action]{
            try {
                while (-not $proc.HasExited) {
                    $line = $proc.StandardOutput.ReadLine()
                    if ($null -eq $line) { break }
                    [System.Threading.Monitor]::Enter($stdoutSync)
                    try { [void]$stdoutBuffer.AppendLine($line) } finally { [System.Threading.Monitor]::Exit($stdoutSync) }
                    if ($ShowOutput) { Write-Host $line }
                }
            } catch { }
        })
        $stderrTask = [System.Threading.Tasks.Task]::Run([Action]{
            try {
                while (-not $proc.HasExited) {
                    $line = $proc.StandardError.ReadLine()
                    if ($null -eq $line) { break }
                    [System.Threading.Monitor]::Enter($stderrSync)
                    try { [void]$stderrBuffer.AppendLine($line) } finally { [System.Threading.Monitor]::Exit($stderrSync) }
                }
            } catch { }
        })

        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        while (-not $proc.HasExited -and $sw.Elapsed.TotalSeconds -lt $MaxWaitSeconds) {
            if ($PollTunnelMs -gt 0 -and (Test-VpnConnectedByIp)) {
                if ($tunnelFlagPath -and -not $tunnelFlagWritten) {
                    try {
                        New-Item -Path $tunnelFlagPath -ItemType File -Force | Out-Null
                        $tunnelFlagWritten = $true
                    } catch { }
                }
                $forceStopped = $true
                Stop-VpnCliRunnerProcessTree -Process $proc
                break
            }
            # Step progress from writer file — never touches stderr (avoids writer blocking).
            if ($StepCallback -and $progressFilePath -and (Test-Path -LiteralPath $progressFilePath)) {
                $progressLines = @(Get-Content -LiteralPath $progressFilePath -ErrorAction SilentlyContinue)
                for ($i = $lastProgressLine; $i -lt $progressLines.Count; $i++) {
                    $line = [string]$progressLines[$i]
                    if ($line) {
                        try { & $StepCallback $line } catch { }
                    }
                }
                $lastProgressLine = $progressLines.Count
            }
            if ($mfaFlagPath -and -not $mfaFlagWritten) {
                $liveText = Get-VpnCliRunnerStreamText -Buffer $stdoutBuffer -SyncRoot $stdoutSync
                if ((Test-VpnCliOutputHasMfaMenu -Text $liveText) -or (Test-VpnCliAuthFailed -Text $liveText)) {
                    try {
                        New-Item -Path $mfaFlagPath -ItemType File -Force | Out-Null
                        $mfaFlagWritten = $true
                    } catch { }
                }
            }
            Start-Sleep -Milliseconds ($(if ($PollTunnelMs -gt 0) { $PollTunnelMs } else { 200 }))
        }
        if (-not $proc.HasExited) {
            $forceStopped = $true
            Stop-VpnCliRunnerProcessTree -Process $proc
        } elseif (-not $forceStopped) {
            [void]$proc.WaitForExit(10000)
        }
        try { $proc.StandardOutput.Close() } catch { }
        try { $proc.StandardError.Close() } catch { }
        try { [void]$stdoutTask.Wait(3000) } catch { }
        try { [void]$stderrTask.Wait(3000) } catch { }
        # Flush any remaining step lines after process exit.
        if ($StepCallback -and $progressFilePath -and (Test-Path -LiteralPath $progressFilePath)) {
            $progressLines = @(Get-Content -LiteralPath $progressFilePath -ErrorAction SilentlyContinue)
            for ($i = $lastProgressLine; $i -lt $progressLines.Count; $i++) {
                $line = [string]$progressLines[$i]
                if ($line) {
                    try { & $StepCallback $line } catch { }
                }
            }
        }

        $output = (Get-VpnCliRunnerStreamText -Buffer $stdoutBuffer -SyncRoot $stdoutSync) +
            (Get-VpnCliRunnerStreamText -Buffer $stderrBuffer -SyncRoot $stderrSync)
        if ($ShowOutput -and $output) { Write-Host $output }

        return @{
            Output         = $output
            ExitCode       = $proc.ExitCode
            ConnectedEarly = (Test-VpnConnectedByIp)
        }
    } finally {
        if ($proc) {
            try { $proc.Dispose() } catch { }
        }
        Remove-Item $Runner.TempDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Invoke-VpnCliStreamPipe {
    param(
        [string]$ConnectAddr,
        [string]$GroupSel,
        [string]$Username,
        [string]$Password,
        [string]$DuoInput,
        [string]$EffectiveDuo,
        [string]$CliPath = $VpnCliPath,
        [bool]$ShowOutput = $false,
        [int]$PollTunnelMs = 300,
        [int]$MaxWaitSeconds = 300,
        [scriptblock]$StepCallback = $null
    )
    if (-not (Test-Path $CliPath)) {
        throw "vpncli not found: $CliPath"
    }
    $runner = New-VpnCliStreamRunner -ConnectAddr $ConnectAddr -GroupSel $GroupSel -Username $Username `
        -Password $Password -DuoInput $DuoInput -EffectiveDuo $EffectiveDuo -CliPath $CliPath
    return Invoke-VpnCliRunnerCmd -Runner $runner -ShowOutput $ShowOutput -PollTunnelMs $PollTunnelMs `
        -MaxWaitSeconds $MaxWaitSeconds -CliPath $CliPath -StepCallback $StepCallback
}

function Invoke-VpnCliCmdPipe {
    param(
        [array]$Steps,
        [string]$CliPath = $VpnCliPath,
        [bool]$ShowOutput = $false,
        [int]$InitialDelayMs = 0,
        [int]$PollTunnelMs = 0,
        [int]$MaxWaitSeconds = 600
    )
    if (-not (Test-Path $CliPath)) {
        throw "vpncli not found: $CliPath"
    }

    $runner = New-VpnCliCmdPipeRunner -Steps $Steps -CliPath $CliPath -InitialDelayMs $InitialDelayMs
    return Invoke-VpnCliRunnerCmd -Runner $runner -ShowOutput $ShowOutput -PollTunnelMs $PollTunnelMs `
        -MaxWaitSeconds $MaxWaitSeconds -CliPath $CliPath
}

# vpncli on Windows: stdout often only drains when read synchronously on the main thread (not background ReadLine).
function Get-VpnSessionText {
    param($Session)
    if ($Session.Sync) {
        return Get-VpnCliBufferText -Buffer $Session.Buffer -SyncRoot $Session.Sync
    }
    return $Session.Buffer.ToString()
}

# Read redirected pipes only after vpncli has exited. Reading while the process is
# still interactive can block on Windows even when no complete line is available.
function Drain-VpnCliOutputAfterExit {
    param($Session)
    $proc = $Session.Process
    if (-not $proc -or -not $proc.StandardOutput) { return }
    if (-not $proc.HasExited) { return }
    if ($Session.OutputDrained) { return }
    $buf = $Session.Buffer
    $echo = $Session.ShowOutput
    $readAny = $false
    foreach ($stream in @($proc.StandardOutput, $proc.StandardError)) {
        if (-not $stream) { continue }
        try {
            $text = $stream.ReadToEnd()
            if ($text) {
                [void]$buf.Append($text)
                if ($echo) { Write-Host -NoNewline $text }
                $readAny = $true
            }
        } catch { }
    }
    $Session.OutputDrained = $true
    if ($echo -and $readAny) { Write-Host "" }
}

function New-VpnCliSession {
    param([string]$CliPath, [bool]$ShowOutput)

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $CliPath
    $psi.Arguments = "-s"
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true

    $proc = [System.Diagnostics.Process]::Start($psi)
    $sync = New-Object object
    $buffer = New-Object System.Text.StringBuilder
    $outputTask = [System.Threading.Tasks.Task]::Run([Action]{
        try {
            while (-not $proc.HasExited) {
                $line = $proc.StandardOutput.ReadLine()
                if ($null -eq $line) { break }
                [System.Threading.Monitor]::Enter($sync)
                try { [void]$buffer.AppendLine($line) } finally { [System.Threading.Monitor]::Exit($sync) }
                if ($ShowOutput) { Write-Host $line }
            }
        } catch { }
    })
    $errorTask = [System.Threading.Tasks.Task]::Run([Action]{
        try {
            while (-not $proc.HasExited) {
                $line = $proc.StandardError.ReadLine()
                if ($null -eq $line) { break }
                [System.Threading.Monitor]::Enter($sync)
                try { [void]$buffer.AppendLine($line) } finally { [System.Threading.Monitor]::Exit($sync) }
                if ($ShowOutput) { Write-Host $line }
            }
        } catch { }
    })
    return @{
        Process    = $proc
        Buffer     = $buffer
        Sync       = $sync
        ShowOutput = $ShowOutput
        Tasks      = @($outputTask, $errorTask)
        OutputDrained = $false
    }
}

# Prompt-driven path disabled: vpncli does not write to redirected pipes on Windows.
# function Test-VpnCliBufferHasOutput { ... }

function Write-VpnConnectResult {
    param(
        [bool]$Connected,
        [string]$Output,
        [bool]$ShowCliOutput,
        [string]$ExpectedServer = ""
    )
    if (-not $ShowCliOutput -and $Output) {
        Write-VpnDiagnosticLogSection -Title 'vpncli output (connect result)' -Body $Output
    }
    $vpnAdapter = Get-VpnTunnelAddress

    if ($vpnAdapter) {
        # Tunnel IP is authoritative; skip Get-VpnSessionStats here — redirected stdin
        # to vpncli can block ReadToEnd() and stall Stage 1 until GUI timeout.
        $server = Resolve-VpnStatusServer -Stats $null -FallbackServer $ExpectedServer
        if ($server) {
            Write-Host "[OK] VPN connected: $server (IP: $($vpnAdapter.IPAddress))" -ForegroundColor Green
        } else {
            Write-Host "[OK] VPN connected (IP: $($vpnAdapter.IPAddress))" -ForegroundColor Green
        }
        return $true
    }
    if ($Connected -or ($Output -match 'Connected')) {
        $stats = Get-VpnSessionStats
        $server = Resolve-VpnStatusServer -Stats $stats -FallbackServer $ExpectedServer
        if ($server) {
            Write-Host "[OK] VPN connected: $server" -ForegroundColor Green
        } else {
            Write-Host "[OK] VPN connected" -ForegroundColor Green
        }
        return $true
    }
    if ($Output -match 'Login denied|Authentication failed|[Aa]ccess denied|登录失败|failed|ʧ') {
        Write-Host "[!!] Authentication failed" -ForegroundColor Red
        return $false
    }
    Write-Host "[??] Check output above (no VPN tunnel IP detected)" -ForegroundColor Yellow
    return $false
}

function Get-VpnResultMarker {
    param(
        [ValidateSet("CONNECTED", "DISCONNECTED", "FAILED", "TIMEOUT")]
        [string]$State
    )
    return "VPN_RESULT=$State"
}

function Write-VpnResultMarker {
    param(
        [ValidateSet("CONNECTED", "DISCONNECTED", "FAILED", "TIMEOUT")]
        [string]$State
    )
    Write-Host (Get-VpnResultMarker -State $State) -ForegroundColor DarkGray
    try { [Console]::Out.Flush() } catch { }
}

function Wait-VpnStepOrDelay {
    param(
        $Session,
        [string]$Pattern,
        [int]$MaxSeconds,
        [switch]$WatchAuthFailure
    )
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    while ($sw.Elapsed.TotalSeconds -lt $MaxSeconds) {
        $text = Get-VpnSessionText -Session $Session
        if ($WatchAuthFailure -and (Test-VpnCliAuthFailed -Text $text)) { return 'auth-failed' }
        if ($text -match $Pattern) { return 'ok' }
        if ($Session.Process -and $Session.Process.HasExited) { return 'exited' }
        Start-Sleep -Milliseconds 200
    }
    return 'timeout'
}

function Wait-ForVpnIpAfterExit {
    param(
        [int]$MaxSeconds = 5,
        [int]$PollMilliseconds = 300
    )
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    while ($sw.Elapsed.TotalSeconds -lt $MaxSeconds) {
        if (Test-VpnConnectedByIp) { return $true }
        Start-Sleep -Milliseconds $PollMilliseconds
    }
    return (Test-VpnConnectedByIp)
}

function Wait-ForVpnTunnelAfterMfa {
    param(
        $Session,
        [int]$MaxSeconds = 50,
        [int]$PollMilliseconds = 300,
        [int]$BannerFirstSendSeconds = 2,
        [int]$ResendSeconds = 1
    )
    $proc = $Session.Process
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $lastSendSecond = -1
    $acceptLogWritten = $false
    while ($sw.Elapsed.TotalSeconds -lt $MaxSeconds) {
        if (Test-VpnConnectedByIp) {
            [void](Send-VpnCliLineIfAlive -Process $proc -Line "exit" -Session $Session -StepLabel 'exit-on-tunnel')
            return $true
        }
        if ($proc -and $proc.HasExited) {
            Write-Host "[..] vpncli exited after MFA/banner wait; checking tunnel IP for 5s..." -ForegroundColor DarkGray
            return (Wait-ForVpnIpAfterExit -MaxSeconds 5 -PollMilliseconds $PollMilliseconds)
        }
        $elapsedWholeSeconds = [int][Math]::Floor($sw.Elapsed.TotalSeconds)
        if ($elapsedWholeSeconds -ge $BannerFirstSendSeconds -and
            ($lastSendSecond -lt 0 -or ($elapsedWholeSeconds - $lastSendSecond) -ge $ResendSeconds)) {
            if (-not $acceptLogWritten) {
                Write-Host "[6/6] Accepting banner/certificate (if prompted)..." -ForegroundColor Gray
                $acceptLogWritten = $true
            }
            [void](Send-VpnCliLineIfAlive -Process $proc -Line "y" -Session $Session -StepLabel 'banner-certificate')
            $lastSendSecond = $elapsedWholeSeconds
        }
        Start-Sleep -Milliseconds $PollMilliseconds
    }
    if (Test-VpnConnectedByIp) {
        [void](Send-VpnCliLineIfAlive -Process $proc -Line "exit" -Session $Session -StepLabel 'exit-on-tunnel')
    }
    return (Test-VpnConnectedByIp)
}

# Read stdout only AFTER all stdin sent (reading during vpncli prompts blocks on Windows).
function Read-VpnCliOutputFinal {
    param(
        $Session,
        [int]$MaxSeconds = 15
    )
    $proc = $Session.Process
    if (-not $proc) { return }
    if (-not $proc.HasExited) {
        [void]$proc.WaitForExit($MaxSeconds * 1000)
    }
    Drain-VpnCliOutputAfterExit -Session $Session
}

function Stop-VpnCliForFailureAndDrain {
    param($Session)
    $proc = $Session.Process
    if (-not $proc) { return }
    if (-not $proc.HasExited) {
        Write-Host "[..] vpncli still running after tunnel wait; stopping it to capture final output..." -ForegroundColor DarkGray
        try { $proc.Kill() } catch { }
        try { [void]$proc.WaitForExit(3000) } catch { }
    }
    Drain-VpnCliOutputAfterExit -Session $Session
}

function Complete-VpnConnectResult {
    param(
        [string]$Output,
        [bool]$Connected,
        [bool]$ShowCliOutput,
        [switch]$PushPath,
        [string[]]$DiagnosticMaskValues = @(),
        [string]$ExpectedServer = ""
    )
    if (Test-VpnCliAuthFailed -Text $Output) {
        if ($Output -match '(?i)connect\s+\S+\d+[A-Za-z@]|contacting host \(\S+\d+[A-Za-z@]') {
            Write-Host "[!!] vpncli received merged stdin (missing line breaks). Retry connect; if this persists, report a bug." -ForegroundColor Red
        }
        if ($Output -match '答：\s*\r?\n\s*>>\s*登录失败|MFA option field') {
            Write-Host "[!!] DUO/MFA input missed (empty answer). Retry vpn-connect and approve push promptly." -ForegroundColor Red
        } else {
            Write-Host "[!!] Login failed. Update credentials: vpn-config set user <netid>" -ForegroundColor Red
        }
        if ($PushPath) {
            Write-DuoPromptDiagnostics -Text $Output -MaskValues $DiagnosticMaskValues
            Write-RecentVpnMfaBuffer -Text $Output -MaskValues $DiagnosticMaskValues
        }
        Write-CiscoLogDiagnostics -MaskValues $DiagnosticMaskValues
        Write-VpnCliTail -Output $Output -Force
        Write-VpnDiagnosticLogHint
        return @{ Connected = $false; CertAccepted = $false; AuthFailed = $true }
    }
    if (Test-VpnConnectedByIp) { $Connected = $true }
    $Connected = Write-VpnConnectResult -Connected $Connected -Output $Output -ShowCliOutput $ShowCliOutput -ExpectedServer $ExpectedServer
    if (-not $Connected) {
        if ($PushPath) {
            Write-DuoPromptDiagnostics -Text $Output -MaskValues $DiagnosticMaskValues
            Write-RecentVpnMfaBuffer -Text $Output -MaskValues $DiagnosticMaskValues
        }
        Write-VpnTunnelDiagnostics
        Write-CiscoLogDiagnostics -MaskValues $DiagnosticMaskValues
        Write-VpnCliTail -Output $Output -Force
        Write-VpnDiagnosticLogHint
    } else {
        Clear-VpnConnectDiagnosticLog
    }
    return @{ Connected = $Connected; CertAccepted = $true; AuthFailed = $false }
}

function Complete-VpnConnectTimed {
    param(
        $Session,
        [bool]$Connected,
        [bool]$ShowCliOutput,
        [int]$ReadSeconds = 15,
        [switch]$PushPath,
        [string[]]$DiagnosticMaskValues = @(),
        [string]$ExpectedServer = ""
    )
    Read-VpnCliOutputFinal -Session $Session -MaxSeconds $ReadSeconds
    $output = Get-VpnSessionText -Session $Session
    $result = Complete-VpnConnectResult -Output $output -Connected $Connected -ShowCliOutput $ShowCliOutput -PushPath:$PushPath -DiagnosticMaskValues $DiagnosticMaskValues -ExpectedServer $ExpectedServer
    if (-not $result.Connected) {
        Stop-VpnCliForFailureAndDrain -Session $Session
        $output = Get-VpnSessionText -Session $Session
        if ($PushPath) {
            Write-DuoPromptDiagnostics -Text $output -MaskValues $DiagnosticMaskValues
            Write-RecentVpnMfaBuffer -Text $output -MaskValues $DiagnosticMaskValues
        }
        Write-VpnCliTail -Output $output -Force
    }
    return $result
}

# Cisco Secure Client 5.x on Windows rejects interactive Process.StandardInput for vpncli -s.
# Feed commands through writer.ps1 | vpncli -s pipe; main process polls for MFA menu and tunnel IP.
function Invoke-VpnConnectCmdPipe {
    param(
        [string]$ConnectAddr,
        $Cred,
        $Config,
        [string]$DuoInputFallback,
        [string]$EffectiveDuo,
        [string]$ConfiguredPushTarget,
        [bool]$ShowCliOutput
    )
    $diagnosticMaskValues = Get-VpnDiagnosticMaskValues -Cred $Cred
    $groupSel = Get-VpnGroupSelection -Config $Config -Session $null

    $duoInput = $null
    if ($EffectiveDuo -eq "push") {
        $duoInput = if ($ConfiguredPushTarget) { $ConfiguredPushTarget } else { Get-DuoCliInput -EffectiveDuo $EffectiveDuo }
    } else {
        $duoInput = $DuoInputFallback
    }

    Write-Host "[->] Starting VPN connection..." -ForegroundColor Cyan
    if ($EffectiveDuo -ne "passcode") {
        Write-Host "[>>] Waiting for DUO approval — approve on your phone when prompted..." -ForegroundColor Yellow
    }

    $stepCallback = {
        param([string]$msg)
        Write-Host $msg -ForegroundColor Gray
    }

    # Must cover writer MFA wait (15s) + DUO/tunnel wait (50s) + connect steps.
    $maxWaitSeconds = 120
    $pipeResult = Invoke-VpnCliStreamPipe -ConnectAddr $ConnectAddr -GroupSel $groupSel -Username $Cred.Username `
        -Password $Cred.Password -DuoInput $duoInput -EffectiveDuo $EffectiveDuo -ShowCliOutput $ShowCliOutput `
        -PollTunnelMs 300 -MaxWaitSeconds $maxWaitSeconds -StepCallback $stepCallback
    $connected = [bool]$pipeResult.ConnectedEarly
    if (-not $connected) { $connected = (Test-VpnConnectedByIp) }
    return Complete-VpnConnectResult -Output $pipeResult.Output -Connected $connected -ShowCliOutput $ShowCliOutput -PushPath:($EffectiveDuo -eq "push") -DiagnosticMaskValues $diagnosticMaskValues -ExpectedServer $Cred.Server
}

function Invoke-VpnConnectTimed {
    param(
        $Session,
        [string]$ConnectAddr,
        $Cred,
        $Config,
        [string]$DuoInputFallback,
        [string]$EffectiveDuo,
        [string]$ConfiguredPushTarget,
        [bool]$ShowCliOutput
    )
    return Invoke-VpnConnectCmdPipe -ConnectAddr $ConnectAddr -Cred $Cred -Config $Config -DuoInputFallback $DuoInputFallback -EffectiveDuo $EffectiveDuo -ConfiguredPushTarget $ConfiguredPushTarget -ShowCliOutput $ShowCliOutput
}

# Invoke-VpnConnectPrompted removed: vpncli does not expose prompts on redirected stdout (Windows).

function Stop-VpnCliSession {
    param($Session, [bool]$Connected)
    $proc = $Session.Process
    if (-not $proc -or $proc.HasExited) { return }
    try {
        if ($Connected) {
            try { Send-VpnCliLine -Process $proc -Line "exit" -Session $Session -StepLabel 'exit' } catch { }
            if (-not $proc.WaitForExit(3000)) { $proc.Kill() }
        } else {
            $proc.Kill()
        }
    } catch { }
    finally {
        try { $proc.Dispose() } catch { }
    }
}

# vpn-connect: 自动连接 VPN / Auto-connect VPN (cmd pipe mode)
# 1. 连接服务器  2. 选择分组  3. 发送用户名  4. 发送密码  5. DUO 验证  6. 接受证书
# 通过 writer.ps1 | vpncli -s 管道方式喂入命令，主进程轮询 MFA 菜单和隧道 IP。
function Connect-Vpn {
    $targetProfile = if ($Preset) { $Preset } else { Get-ActiveProfile }
    $usingPresetProfile = Test-PresetProfileName -Name $targetProfile

    # 优先使用显式/活跃 Profile，回退到旧版配置 / Try explicit/active profile first, fall back to legacy config
    $cred = $null
    $config = $null
    if ($targetProfile) {
        $cred = Load-ProfileCredentials -Name $targetProfile
        $config = Load-ProfileConfig -Name $targetProfile
    }
    if (-not $Preset -and -not $cred) { $cred = Load-VpnCredentials }
    if (-not $Preset -and -not $config) { $config = Load-Config }
    if (-not $cred) {
        if ($Preset) {
            Write-Host "[!!] Preset profile '$Preset' has no saved credentials yet. Save it first in GUI or with vpn-config." -ForegroundColor Red
        }
        Write-VpnResultMarker -State FAILED
        return
    }
    if (-not $config) {
        if ($Preset) {
            Write-Host "[!!] Preset profile '$Preset' has no saved config yet. Save it first in GUI or with vpn-config." -ForegroundColor Red
        }
        Write-VpnResultMarker -State FAILED
        return
    }

    $server = if ($usingPresetProfile) { Get-PresetProfileServer -Name $targetProfile } else { $cred.Server }
    if (-not $server) { $server = $cred.Server }
    $cred.Server = $server

    if (Test-VpnConnectedForStatus) {
        Write-Host "[OK] VPN already connected" -ForegroundColor Green
        Show-VpnConnectionStatus
        Write-VpnResultMarker -State CONNECTED
        return
    }

    if (-not (Test-VpnAgentRunning)) {
        Write-VpnResultMarker -State FAILED
        return
    }

    if (-not (Stop-CiscoClientBlockers)) {
        Write-VpnResultMarker -State FAILED
        return
    }

    # Resolve DUO method: explicit param > config saved value > default "push"
    $effectiveDuo = $DuoMethod
    if (-not $PSBoundParameters.ContainsKey('DuoMethod') -and $config.DuoMethod) {
        $effectiveDuo = $config.DuoMethod
    }
    if (-not (Test-SupportedDuoMethod -Method $effectiveDuo)) {
        Write-Host "[!!] Unsupported DUO method '$effectiveDuo'. Supported methods: push, passcode" -ForegroundColor Red
        Write-Host "     If this came from saved config, run: vpn-config set duo push" -ForegroundColor Yellow
        Write-VpnResultMarker -State FAILED
        return
    }

    Write-Host "[->] Connecting to: $server" -ForegroundColor Cyan
    Write-Host "     User: $($cred.Username)" -ForegroundColor Gray
    Write-Host "     DUO method: $effectiveDuo" -ForegroundColor Gray
    $configuredPushTarget = Normalize-DuoPushTarget -Value $config.DuoPushTarget
    if ($configuredPushTarget) {
        Write-Host "     Push target: menu $configuredPushTarget" -ForegroundColor Gray
    } elseif ($effectiveDuo -eq "push") {
        Write-Host "     Push target: (blank, auto; optional if only one DUO phone)" -ForegroundColor DarkGray
    }

    # Determine DUO second factor input (push is resolved from the live MFA menu if needed).
    $totpForDuo = $null
    if ($effectiveDuo -eq "passcode") {
        $totpForDuo = Get-TOTPCode
        if ($totpForDuo) {
            Write-Host "     TOTP code: $totpForDuo" -ForegroundColor Gray
        } else {
            Write-Host "[!!] TOTP secret not found. Run: vpn-config totp" -ForegroundColor Red
            Write-VpnResultMarker -State FAILED
            return
        }
    }
    $duoInput = Get-DuoCliInput -EffectiveDuo $effectiveDuo -TotpCode $totpForDuo

    $showCliOutput = ($VerbosePreference -eq 'Continue') -or ($env:VPN_DEBUG -eq '1')

    if (-not (Test-Path $VpnCliPath)) {
        Write-Host "[!!] vpncli not found: $VpnCliPath" -ForegroundColor Red
        Write-VpnResultMarker -State FAILED
        return
    }

    Write-Host "[..] Connecting..." -ForegroundColor Yellow
    Write-Host "[*] Automated mode: do not type here; script sends all vpncli input." -ForegroundColor DarkGray
    if ($showCliOutput) {
        Write-Host "[*] VPN_DEBUG: vpncli log prints after steps complete (mid-connect read would block)." -ForegroundColor DarkGray
    }

    $connectAddr = $server
    if ((-not $usingPresetProfile) -and $config.Port -and $config.Port -ne "443") {
        $connectAddr = "${server}:$($config.Port)"
    }

    $connected = $false
    $resultMarkerWritten = $false
    Clear-VpnConnectDiagnosticLog

    try {
        $connectParams = @{
            ConnectAddr          = $connectAddr
            Cred                 = $cred
            Config               = $config
            DuoInputFallback     = $duoInput
            EffectiveDuo         = $effectiveDuo
            ConfiguredPushTarget = $configuredPushTarget
            ShowCliOutput        = $showCliOutput
        }
        $result = Invoke-VpnConnectCmdPipe @connectParams
        $connected = $result.Connected
    } catch {
        $errorText = $_.Exception.Message
        if (-not $errorText) { $errorText = "$_" }
        Write-Host "[!!] Error: $errorText" -ForegroundColor Red
        Write-VpnResultMarker -State FAILED
        $resultMarkerWritten = $true
    }
    if (-not $resultMarkerWritten) {
        if ($connected) {
            Write-VpnResultMarker -State CONNECTED
        } else {
            Write-VpnResultMarker -State FAILED
        }
    }
}

# vpn-disconnect: 断开 VPN 并重启 GUI 客户端 / Disconnect VPN and restart GUI client
function Disconnect-Vpn {
    Write-Host "[x] Disconnecting VPN..." -ForegroundColor Cyan
    Invoke-VpnCliDisconnectQuiet
    & taskkill.exe /IM vpncli.exe /F /T 2>$null | Out-Null
    Write-Host "[OK] Disconnected" -ForegroundColor Green
    Write-VpnResultMarker -State DISCONNECTED

    # Restart GUI client if it was killed during connect
    $guiPath = "C:\Program Files (x86)\Cisco\Cisco Secure Client\csc_ui.exe"
    if (Test-Path $guiPath) {
        Start-Process $guiPath
        if ($env:VPN_DEBUG -eq '1') {
            Write-Host "[*] GUI client restarted" -ForegroundColor Gray
        }
    }
}

# ---------- Main Logic ----------

if ($LoadFunctionsOnly) { return }

# One-time legacy migration (root files -> profiles/default)
Migrate-LegacyConfigIfNeeded

if ($MigrateOnly) {
    exit 0
}

if ($Reconfigure -or $Reset) {
    # Full reset: clear legacy + all profiles + TOTP
    Remove-Item $ConfigFile -Force -ErrorAction SilentlyContinue
    Remove-Item $CredFile -Force -ErrorAction SilentlyContinue
    Remove-Item $TotpFile -Force -ErrorAction SilentlyContinue
    if (Test-Path $ProfilesDir) { Remove-Item $ProfilesDir -Recurse -Force }
    Remove-Item $ProfilesIndex -Force -ErrorAction SilentlyContinue
    Remove-Item $ActiveProfileFile -Force -ErrorAction SilentlyContinue
    Write-Host "[*] All configuration cleared." -ForegroundColor Yellow
    if ($Reset) { exit 0 }
    # $Reconfigure continues to interactive setup
}

# ---------- Profile Commands ----------
if ($Add) {
    Add-VpnProfile
    exit 0
}
if ($Ls) {
    # Alias: vpn-ls -> vpn-config -Brief
    Show-Config -Brief
    exit 0
}
if ($Config) {
    if ($Brief) {
        Show-Config -Brief
    } else {
        Show-Config
    }
    exit 0
}
if ($ConfigJson) {
    (Get-ProfileSnapshots) | ConvertTo-Json -Depth 5
    exit 0
}
if ($ProfileUpsert) {
    try {
        $snapshot = Save-VpnProfileCore -Name $ProfileName -Server $Server -Group $Group -Port $Port -Protocol $Protocol `
            -Username $Username -Password $Password -DuoMethod $DuoMethod -PushTo $PushTo `
            -PreservePassword:$PreservePassword -SetActive:$SetActive
        $snapshot | ConvertTo-Json -Depth 4
        exit 0
    } catch {
        Write-Error $_
        exit 1
    }
}
if ($Use) {
    Use-VpnProfile $Use
    exit 0
}
if ($Rm) {
    Remove-VpnProfile -Name $Rm -Force:$Force
    exit 0
}
if ($Edit) {
    Edit-VpnProfile $Edit
    exit 0
}
if ($Set) {
    Set-VpnSetting $Set $SetValue
    exit 0
}

if ($List) {
    $activeProfile = Get-ActiveProfile
    Write-Host ""
    Write-Host "VPN Commands:" -ForegroundColor Cyan
    if ($activeProfile) {
        Write-Host "  Active profile: $activeProfile" -ForegroundColor Green
    }
    Write-Host "-------------------------------------------" -ForegroundColor DarkGray
    Write-Host "  vpn              " -NoNewline; Write-Host "-> Show this list" -ForegroundColor Gray
    Write-Host "  vpn-connect      " -NoNewline; Write-Host "-> Connect (DUO push, or -Preset dku|duke)" -ForegroundColor Gray
    Write-Host "  vpn-disconnect   " -NoNewline; Write-Host "-> Disconnect" -ForegroundColor Gray
    Write-Host "  vpn-status       " -NoNewline; Write-Host "-> Show status" -ForegroundColor Gray
    Write-Host "  vpn-gui          " -NoNewline; Write-Host "-> Launch GUI manager" -ForegroundColor Gray
    Write-Host "-------------------------------------------" -ForegroundColor DarkGray
    Write-Host "  Configuration (vpn-config):" -ForegroundColor Yellow
    Write-Host "  vpn-config              " -NoNewline; Write-Host "-> Show all settings" -ForegroundColor Gray
    Write-Host "  vpn-config list         " -NoNewline; Write-Host "-> List all profiles" -ForegroundColor Gray
    Write-Host "  vpn-config add          " -NoNewline; Write-Host "-> Add new profile" -ForegroundColor Gray
    Write-Host "  vpn-config use <name>   " -NoNewline; Write-Host "-> Switch active profile" -ForegroundColor Gray
    Write-Host "  vpn-config set <k> <v>  " -NoNewline; Write-Host "-> Quick setting change" -ForegroundColor Gray
    Write-Host "  vpn-config totp         " -NoNewline; Write-Host "-> Save TOTP secret" -ForegroundColor Gray
    Write-Host "  vpn-config rm <name>    " -NoNewline; Write-Host "-> Remove a profile" -ForegroundColor Gray
    Write-Host "  vpn-config reset-all    " -NoNewline; Write-Host "-> Full reset and reconfigure" -ForegroundColor Gray
    Write-Host "-------------------------------------------" -ForegroundColor DarkGray
    Write-Host ""
    exit 0
}

if ($Help) {
    Write-Host ""
    Write-Host "Cisco Secure Client Auto-Connect (with DUO 2FA)" -ForegroundColor Cyan
    Write-Host "===============================================" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "USAGE:" -ForegroundColor Yellow
    Write-Host "  .\vpn-auto-connect.ps1 [options]"
    Write-Host ""
    Write-Host "CONNECTION:" -ForegroundColor Yellow
    Write-Host "  (no args)                  First-time setup + connect"
    Write-Host "  -Connect                   Connect using saved credentials"
    Write-Host "  -Connect -Preset <name>    Connect using preset profile (dku or duke)"
    Write-Host "  -Connect -DuoMethod <m>    Connect with specific DUO method"
    Write-Host "  -Disconnect                Disconnect VPN"
    Write-Host "  -Status                    Show connection status"
    Write-Host ""
    Write-Host "CONFIGURATION (vpn-config subcommands):" -ForegroundColor Yellow
    Write-Host "  vpn-config                 Show all settings"
    Write-Host "  vpn-config list            List all profiles"
    Write-Host "  vpn-config add             Add new VPN profile"
    Write-Host "  vpn-config use <name>      Switch active profile"
    Write-Host "  vpn-config set <k> <v>     Change a single setting"
    Write-Host "    Keys: server, group, port, protocol, user, duo, push-target"
    Write-Host "  vpn-config totp            Save / update TOTP secret"
    Write-Host "  vpn-config rm <name>       Remove a profile"
    Write-Host "  vpn-config reset-all       Full reset and re-setup"
    Write-Host ""
    Write-Host "DUO METHODS:" -ForegroundColor Yellow
    Write-Host "  push       (default) Send push notification to phone"
    Write-Host "  passcode   Auto-generate TOTP code (fully automatic)"
    Write-Host ""
    Write-Host "EXAMPLES:" -ForegroundColor Yellow
    Write-Host "  .\vpn-auto-connect.ps1                          # First setup"
    Write-Host "  .\vpn-auto-connect.ps1 -Connect                 # Connect (DUO push)"
    Write-Host "  .\vpn-auto-connect.ps1 -Connect -Preset duke    # Connect Duke preset"
    Write-Host "  .\vpn-auto-connect.ps1 -Connect -DuoMethod passcode  # Full auto"
    Write-Host ""
    Write-Host "GLOBAL COMMANDS:" -ForegroundColor Yellow
    Write-Host "  vpn              List all available commands"
    Write-Host "  vpn-connect      Connect (DUO push, or -Preset dku|duke)"
    Write-Host "  vpn-disconnect   Disconnect"
    Write-Host "  vpn-status       Show status"
    Write-Host "  vpn-gui          Launch GUI manager"
    Write-Host ""
    Write-Host "CONFIGURATION (vpn-config):" -ForegroundColor Yellow
    Write-Host "  vpn-config                 Show all settings"
    Write-Host "  vpn-config list            List all profiles"
    Write-Host "  vpn-config add             Add new profile"
    Write-Host "  vpn-config use <name>      Switch active profile"
    Write-Host "  vpn-config set <k> <v>     Quick setting change"
    Write-Host "  vpn-config totp            Save TOTP secret"
    Write-Host "  vpn-config rm <name>       Remove a profile"
    Write-Host "  vpn-config reset-all       Full reset and reconfigure"
    Write-Host ""
    Write-Host "CONFIG DIRECTORY:" -ForegroundColor Yellow
    Write-Host "  $ConfigDir"
    Write-Host ""
    exit 0
}

if ($SaveCredentials) {
    Save-VpnCredentials
}
elseif ($SaveTOTP) {
    Save-TOTPSecret
}
elseif ($Connect) {
    Connect-Vpn
}
elseif ($Disconnect) {
    Disconnect-Vpn
}
elseif ($Status) {
    Get-VpnStatus
}
else {
    # Default: first-time setup + connect
    $config = Load-Config
    if (-not $config) {
        Write-Host ""
        Write-Host "=== First-Time Setup ===" -ForegroundColor Yellow
        Write-Host ""

        Write-Host "[1/4] VPN Server" -ForegroundColor Cyan
        Write-Host "  Examples: portal.dukekunshan.edu.cn, vpn.company.com, 10.0.0.1" -ForegroundColor Gray
        $server = Read-Host "  Enter VPN server address"
        Write-Host ""

        Write-Host "[2/4] VPN Group" -ForegroundColor Cyan
        Write-Host "  Examples: -Default-, Library Resources Only" -ForegroundColor Gray
        Write-Host "  Leave blank if no group selection is needed" -ForegroundColor Gray
        $group = Read-Host "  Enter VPN Group"
        Write-Host ""

        Write-Host "[3/4] Port (optional)" -ForegroundColor Cyan
        Write-Host "  Default: 443 (SSL)" -ForegroundColor Gray
        Write-Host "  Examples: 443, 8443, 10443" -ForegroundColor Gray
        $port = Read-Host "  Enter port (Enter for default)"
        if (-not $port) { $port = "443" }
        Write-Host ""

        Write-Host "[4/4] Protocol" -ForegroundColor Cyan
        Write-Host "  Options:" -ForegroundColor Gray
        Write-Host "    ssl    - SSL/HTTPS (most common, default)" -ForegroundColor Gray
        Write-Host "    ipsec  - IPSec/IKEv2" -ForegroundColor Gray
        Write-Host "    any    - Let client auto-detect" -ForegroundColor Gray
        $protocol = Read-Host "  Enter protocol (Enter for ssl)"
        if (-not $protocol) { $protocol = "ssl" }
        Write-Host ""

        Save-Config -Server $server -Group $group -Port $port -Protocol $protocol
        Save-VpnCredentials
    }

    $cred = Load-VpnCredentials
    if ($cred) {
        Connect-Vpn
    }
}
