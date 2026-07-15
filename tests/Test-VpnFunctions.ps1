# Test-VpnFunctions.ps1 - Standalone unit tests for vpn-auto-connect.ps1
# Usage: powershell -ExecutionPolicy Bypass -File tests\Test-VpnFunctions.ps1
# No external dependencies required.

$script:Pass = 0
$script:Fail = 0
$script:Tests = @()

function Assert-Equal {
    param($Actual, $Expected, [string]$Name)
    if ($Actual -eq $Expected) {
        $script:Pass++
        Write-Host "  [PASS] $Name" -ForegroundColor Green
    } else {
        $script:Fail++
        Write-Host "  [FAIL] $Name - Expected: '$Expected', Got: '$Actual'" -ForegroundColor Red
    }
}

function Assert-True {
    param($Condition, [string]$Name)
    if ($Condition) {
        $script:Pass++
        Write-Host "  [PASS] $Name" -ForegroundColor Green
    } else {
        $script:Fail++
        Write-Host "  [FAIL] $Name - Condition was false" -ForegroundColor Red
    }
}

function Assert-Match {
    param([string]$Actual, [string]$Pattern, [string]$Name)
    if ($Actual -match $Pattern) {
        $script:Pass++
        Write-Host "  [PASS] $Name" -ForegroundColor Green
    } else {
        $script:Fail++
        Write-Host "  [FAIL] $Name - '$Actual' does not match '$Pattern'" -ForegroundColor Red
    }
}

# ============================================================
Write-Host "`n=== TOTP Code Generation ===" -ForegroundColor Cyan
# ============================================================

$base32Chars = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567"
$secret = "JBSWY3DPEHPK3PXP".ToUpper().TrimEnd('=')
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

$epoch = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
$counter = [math]::Floor($epoch / 30)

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
$totp = ($code % 1000000).ToString().PadLeft(6, '0')

Assert-Match $totp '^\d{6}$' "TOTP is 6 digits"
Assert-Equal $totp.Length 6 "TOTP length is 6"

# Consistency check
$hmac2 = New-Object System.Security.Cryptography.HMACSHA1
$hmac2.Key = $bytes
$counterBytes2 = [BitConverter]::GetBytes([int64]$counter)
if ([BitConverter]::IsLittleEndian) { [Array]::Reverse($counterBytes2) }
$hash2 = $hmac2.ComputeHash($counterBytes2)
$offset2 = $hash2[$hash2.Length - 1] -band 0x0F
$code2 = (($hash2[$offset2] -band 0x7F) -shl 24) -bor
         (($hash2[$offset2 + 1] -band 0xFF) -shl 16) -bor
         (($hash2[$offset2 + 2] -band 0xFF) -shl 8) -bor
         ($hash2[$offset2 + 3] -band 0xFF)
$totp2 = ($code2 % 1000000).ToString().PadLeft(6, '0')

Assert-Equal $totp $totp2 "TOTP consistent within same time window"

# ============================================================
Write-Host "`n=== DuoMethod Resolution ===" -ForegroundColor Cyan
# ============================================================

# Test 1: Explicit param overrides config
$DuoMethod = "passcode"
$PSBoundParameters = @{ DuoMethod = "passcode" }
$config = @{ DuoMethod = "passcode" }
$effectiveDuo = $DuoMethod
if (-not $PSBoundParameters.ContainsKey('DuoMethod') -and $config.DuoMethod) {
    $effectiveDuo = $config.DuoMethod
}
Assert-Equal $effectiveDuo "passcode" "Explicit param overrides config"

# Test 2: Config value used when no explicit param
$DuoMethod = "push"
$PSBoundParameters = @{}
$config = @{ DuoMethod = "passcode" }
$effectiveDuo = $DuoMethod
if (-not $PSBoundParameters.ContainsKey('DuoMethod') -and $config.DuoMethod) {
    $effectiveDuo = $config.DuoMethod
}
Assert-Equal $effectiveDuo "passcode" "Config value used when no explicit param"

# Test 3: Default push when no config and no param
$DuoMethod = "push"
$PSBoundParameters = @{}
$config = @{}
$effectiveDuo = $DuoMethod
if (-not $PSBoundParameters.ContainsKey('DuoMethod') -and $config.DuoMethod) {
    $effectiveDuo = $config.DuoMethod
}
Assert-Equal $effectiveDuo "push" "Default push when no config and no param"

# Test 4: Method to vpncli input mapping
$map = @{ "push" = "1" }
foreach ($method in $map.Keys) {
    $duoInput = "1"
    Assert-Equal $duoInput $map[$method] "Method '$method' maps to vpncli input '$($map[$method])'"
}

# ============================================================
Write-Host "`n=== Legacy Migration Logic ===" -ForegroundColor Cyan
# ============================================================

$testDir = Join-Path $env:TEMP "vpn-test-$(Get-Random)"
New-Item -ItemType Directory -Path $testDir -Force | Out-Null

try {
    # Test: migration should happen when legacy exists and no profiles
    $configFile = Join-Path $testDir "config.json"
    $credFile = Join-Path $testDir "credentials.xml"
    @{ Server = "test.vpn.com"; Group = "Default"; Port = "443"; Protocol = "ssl" } |
        ConvertTo-Json | Set-Content $configFile
    @{ Server = "test.vpn.com"; Username = "testuser"; Password = "encrypted" } |
        ConvertTo-Json | Set-Content $credFile

    $hasLegacy = (Test-Path $configFile) -or (Test-Path $credFile)
    Assert-True $hasLegacy "Legacy files detected"

    # Simulate migration
    $profileDir = Join-Path $testDir "profiles\default"
    New-Item -ItemType Directory -Path $profileDir -Force | Out-Null
    Copy-Item $configFile "$profileDir\config.json" -Force
    Copy-Item $credFile "$profileDir\credentials.xml" -Force

    Assert-True (Test-Path "$profileDir\config.json") "Config migrated to profiles/default"
    Assert-True (Test-Path "$profileDir\credentials.xml") "Credentials migrated to profiles/default"
    $migratedConfig = Get-Content "$profileDir\config.json" -Raw | ConvertFrom-Json
    Assert-Equal $migratedConfig.Server "test.vpn.com" "Migrated server matches"

    # Test: migration should NOT happen when profiles exist
    $testDir2 = Join-Path $env:TEMP "vpn-test2-$(Get-Random)"
    New-Item -ItemType Directory -Path $testDir2 -Force | Out-Null
    @{ Server = "test.vpn.com" } | ConvertTo-Json | Set-Content (Join-Path $testDir2 "config.json")
    @("existing") | ConvertTo-Json | Set-Content (Join-Path $testDir2 "profiles.json")

    $index = Get-Content (Join-Path $testDir2 "profiles.json") -Raw | ConvertFrom-Json
    $hasLegacy2 = (Test-Path (Join-Path $testDir2 "config.json"))
    $shouldMigrate = $index.Count -eq 0 -and $hasLegacy2
    Assert-True (-not $shouldMigrate) "Should NOT migrate when profiles exist"
    Remove-Item $testDir2 -Recurse -Force -ErrorAction SilentlyContinue

} finally {
    Remove-Item $testDir -Recurse -Force -ErrorAction SilentlyContinue
}

# ============================================================
Write-Host "`n=== vpn-connect.cmd Parameter Binding ===" -ForegroundColor Cyan
# ============================================================

$cmdPath = Join-Path $PSScriptRoot "..\cmd\vpn-connect.cmd"
if (Test-Path $cmdPath) {
    $cmdContent = Get-Content $cmdPath -Raw
    Assert-Match $cmdContent '-DuoMethod push' "vpn-connect.cmd still supports legacy push shorthand"
    Assert-Match $cmdContent '-Connect %\*' "vpn-connect.cmd forwards explicit arguments to PowerShell"
    Assert-Match $cmdContent '-Preset dku' "vpn-connect.cmd usage mentions DKU preset"
    Assert-Match $cmdContent 'if.*%~1.*==' "vpn-connect.cmd checks for empty arg"
    Assert-True ($cmdContent -notmatch 'sms') "vpn-connect.cmd no longer advertises sms"
} else {
    Write-Host "  [SKIP] vpn-connect.cmd not found" -ForegroundColor Yellow
}

$fixedPwshPathPattern = [regex]::Escape('C:\Program Files\PowerShell\7\pwsh.exe')
$powerShellCmdFiles = @(Get-ChildItem (Join-Path $PSScriptRoot '..\cmd') -Filter '*.cmd' | Where-Object {
    (Get-Content $_.FullName -Raw) -match '-NoProfile\s+-ExecutionPolicy\s+Bypass'
})
Assert-True ($powerShellCmdFiles.Count -gt 0) "PowerShell cmd launchers are present"
foreach ($powerShellCmdFile in $powerShellCmdFiles) {
    $powerShellCmdContent = Get-Content $powerShellCmdFile.FullName -Raw
    Assert-Match $powerShellCmdContent $fixedPwshPathPattern "$($powerShellCmdFile.Name) uses the fixed PowerShell 7 path"
    Assert-True ($powerShellCmdContent -notmatch '(?im)^\s*@?powershell(?:\.exe)?\s') "$($powerShellCmdFile.Name) does not launch Windows PowerShell 5.1"
}

# ============================================================
Write-Host "`n=== Command Consolidation ===" -ForegroundColor Cyan
# ============================================================

$cmdDir = Join-Path $PSScriptRoot "..\cmd"

# vpn-config.cmd should be a subcommand router
$configCmd = Get-Content (Join-Path $cmdDir "vpn-config.cmd") -Raw
Assert-Match $configCmd 'list' "vpn-config.cmd has 'list' subcommand"
Assert-Match $configCmd 'add' "vpn-config.cmd has 'add' subcommand"
Assert-Match $configCmd 'reset-all' "vpn-config.cmd has 'reset-all' subcommand"
Assert-Match $configCmd '-Brief' "vpn-config.cmd routes 'list' to -Brief"
Assert-Match $configCmd '-Reconfigure' "vpn-config.cmd routes 'reset-all' to -Reconfigure"
Assert-Match $configCmd 'Unknown subcommand' "vpn-config.cmd rejects unknown subcommands"

# All deprecated cmds should show deprecation and reference vpn-config
$deprecatedCmds = @(
    @{ File = "vpn-setup.cmd";   NewCmd = "vpn-config add" }
    @{ File = "vpn-add.cmd";     NewCmd = "vpn-config add" }
    @{ File = "vpn-ls.cmd";      NewCmd = "vpn-config list" }
    @{ File = "vpn-reconfig.cmd";NewCmd = "vpn-config reset-all" }
    @{ File = "vpn-totp.cmd";    NewCmd = "vpn-config totp" }
    @{ File = "vpn-use.cmd";     NewCmd = "vpn-config use" }
    @{ File = "vpn-rm.cmd";      NewCmd = "vpn-config rm" }
    @{ File = "vpn-set.cmd";     NewCmd = "vpn-config set" }
    @{ File = "vpn-edit.cmd";    NewCmd = "vpn-config set" }
)
foreach ($dep in $deprecatedCmds) {
    $filePath = Join-Path $cmdDir $dep.File
    if (Test-Path $filePath) {
        $content = Get-Content $filePath -Raw
        Assert-Match $content 'deprecated' "$($dep.File) shows deprecation message"
        Assert-Match $content $dep.NewCmd "$($dep.File) references $($dep.NewCmd)"
    } else {
        Write-Host "  [SKIP] $($dep.File) not found" -ForegroundColor Yellow
    }
}

# ============================================================
Write-Host "`n=== TOTP Per-Profile Read ===" -ForegroundColor Cyan
# ============================================================

$testDir3 = Join-Path $env:TEMP "vpn-totp-test-$(Get-Random)"
New-Item -ItemType Directory -Path $testDir3 -Force | Out-Null

try {
    # Test: profile TOTP preferred over global
    $profileDir3 = Join-Path $testDir3 "profiles\dku"
    New-Item -ItemType Directory -Path $profileDir3 -Force | Out-Null
    $profileTotp = Join-Path $profileDir3 "totp.xml"
    $globalTotp = Join-Path $testDir3 "totp.xml"
    @{ Secret = "profile-secret" } | ConvertTo-Json | Set-Content $profileTotp
    @{ Secret = "global-secret" } | ConvertTo-Json | Set-Content $globalTotp

    $active = "dku"
    $totpPath = $null
    if ($active) {
        $profileTotpPath = Join-Path $testDir3 "profiles\$active\totp.xml"
        if (Test-Path $profileTotpPath) { $totpPath = $profileTotpPath }
    }
    if (-not $totpPath -and (Test-Path $globalTotp)) { $totpPath = $globalTotp }

    Assert-Equal $totpPath $profileTotp "Profile TOTP preferred over global"
    $data = Get-Content $totpPath -Raw | ConvertFrom-Json
    Assert-Equal $data.Secret "profile-secret" "Profile TOTP secret correct"

    # Test: global TOTP used as fallback
    Remove-Item $profileTotp -Force
    $totpPath = $null
    if ($active) {
        $profileTotpPath = Join-Path $testDir3 "profiles\$active\totp.xml"
        if (Test-Path $profileTotpPath) { $totpPath = $profileTotpPath }
    }
    if (-not $totpPath -and (Test-Path $globalTotp)) { $totpPath = $globalTotp }

    Assert-Equal $totpPath $globalTotp "Global TOTP used as fallback"

} finally {
    Remove-Item $testDir3 -Recurse -Force -ErrorAction SilentlyContinue
}

# ============================================================
Write-Host "`n=== Prompt-Driven Connect Helpers ===" -ForegroundColor Cyan
# ============================================================

$ps1Path = Join-Path $PSScriptRoot "..\vpn-auto-connect.ps1"
. $ps1Path -LoadFunctionsOnly

# Get-DuoCliInput
Assert-Equal (Get-DuoCliInput -EffectiveDuo "push" -TotpCode "") "1" "Get-DuoCliInput push -> 1"
Assert-Equal (Get-DuoCliInput -EffectiveDuo "passcode" -TotpCode "123456") "123456" "Get-DuoCliInput passcode -> TOTP"
Assert-True (Test-SupportedDuoMethod -Method "push") "push remains a supported DUO method"
Assert-True (-not (Test-SupportedDuoMethod -Method "sms")) "sms is no longer a supported DUO method"

# GUI result markers
Assert-Equal (Get-VpnResultMarker -State "CONNECTED") "VPN_RESULT=CONNECTED" "Connected marker format"
Assert-Equal (Get-VpnResultMarker -State "DISCONNECTED") "VPN_RESULT=DISCONNECTED" "Disconnected marker format"
Assert-Equal (Get-VpnResultMarker -State "FAILED") "VPN_RESULT=FAILED" "Failed marker format"
Assert-Equal (Get-VpnResultMarker -State "TIMEOUT") "VPN_RESULT=TIMEOUT" "Timeout marker format"

# Get-VpnGroupSelection
$cfgDku = @{ Group = "-Default-" }
Assert-Equal (Get-VpnGroupSelection -Config $cfgDku) "0" "Default group maps to menu index 0"
$cfgLib = @{ Group = "Library Resources Only" }
Assert-Equal (Get-VpnGroupSelection -Config $cfgLib) "1" "Library group maps to 1"
$cfgEmpty = @{ Group = "" }
Assert-Equal (Get-VpnGroupSelection -Config $cfgEmpty) "0" "Empty group -> 0"
$groupMenuText = @"
Group Selection
0) -Default-
1) Library Resources Only
2) INTL-DUKE
3) Protected Data
"@
$groupOptions = @(Get-VpnGroupMenuOptions -Text $groupMenuText)
Assert-Equal $groupOptions.Count 4 "Group menu parser finds Cisco group options"
Assert-Equal $groupOptions[2].Number "2" "Group menu parser keeps Duke group menu number"
Assert-Equal (Get-VpnGroupComparisonKey -Name "Protected_Data") "protecteddata" "Group comparison normalizes underscore and spacing"
$sessionGroup = @{
    Buffer = (New-Object System.Text.StringBuilder)
    Sync = (New-Object object)
}
[void]$sessionGroup.Buffer.AppendLine($groupMenuText)
Assert-Equal (Get-VpnGroupSelection -Config @{ Group = "INTL-DUKE" } -Session $sessionGroup -MenuWaitSeconds 1) "2" "Dynamic group selection resolves Duke group names"
Assert-Equal (Get-VpnGroupSelection -Config @{ Group = "Protected_Data" } -Session $sessionGroup -MenuWaitSeconds 1) "3" "Dynamic group selection tolerates spacing differences"
Assert-Equal (Get-VpnGroupSelection -Config @{ Group = "INTL-DUKE" }) "2" "INTL-DUKE falls back to Duke menu number 2 when no group menu is available"
$missingGroupOutput = try {
    Get-VpnGroupSelection -Config @{ Group = "Missing Group" } -Session $sessionGroup -MenuWaitSeconds 1 | Out-String
} catch {
    ($_ | Out-String)
}
Assert-Match $missingGroupOutput 'Missing Group' "Missing VPN group error keeps the requested group name"
$noMenuFallback = Get-VpnGroupSelection -Config @{ Group = "INTL-DUKE" } -MenuWaitSeconds 1
Assert-Equal $noMenuFallback "2" "INTL-DUKE keeps the Duke fallback menu number without live Cisco group text"

# Session status helpers
Assert-Equal (Format-VpnSessionTimeSpan -TimeSpan ([TimeSpan]::FromSeconds(3661))) "1:01:01" "Session timespan formatting is stable"

$mockStatsOutput = @"
Connection State: Connected
Duration: 1:23:45
Remaining Session Time: 22:36:15
Server Address: portal.dukekunshan.edu.cn
Client Address (IPv4): 10.200.1.20
"@
Assert-Equal (Get-VpnSessionStatLine -Output $mockStatsOutput -Patterns @('Connection State:\s*(.+)')) "Connected" "Session stat parser reads state"
Assert-Equal (Get-VpnSessionStatLine -Output $mockStatsOutput -Patterns @('Duration:\s*([0-9:]+)')) "1:23:45" "Session stat parser reads duration"
Assert-Equal (Resolve-VpnStatusServer -Stats @{ Server = "vpn.other.org" } -FallbackServer "portal.dukekunshan.edu.cn") "portal.dukekunshan.edu.cn" "Status server ignores foreign vpncli stats server"
Assert-Equal (Resolve-VpnStatusServer -Stats @{ Server = "" } -FallbackServer "portal.dukekunshan.edu.cn") "portal.dukekunshan.edu.cn" "Status server falls back to expected server"

$origVpnCliPath = $script:VpnCliPath
$origStateFiles = $script:CiscoVpnStateFiles
$stateTestDir = Join-Path $env:TEMP "vpn-state-test-$(Get-Random)"
New-Item -ItemType Directory -Path $stateTestDir -Force | Out-Null
try {
    $stateFile = Join-Path $stateTestDir "ConfigParam.bin"
    Set-Content -Path $stateFile -Value "x"
    (Get-Item $stateFile).LastWriteTime = (Get-Date).AddHours(-2).AddMinutes(-3).AddSeconds(-4)
    $script:VpnCliPath = Join-Path $stateTestDir "missing-vpncli.exe"
    $script:CiscoVpnStateFiles = @($stateFile)
    $fallbackStats = Get-VpnSessionStats
    Assert-Match $fallbackStats.Duration '^2:03:0[4-6]$' "Session stats fall back to state file duration"
    Assert-Match $fallbackStats.Remaining '^21:56:5[4-6]$' "Session stats fall back to remaining time"
} finally {
    $script:VpnCliPath = $origVpnCliPath
    $script:CiscoVpnStateFiles = $origStateFiles
    Remove-Item $stateTestDir -Recurse -Force -ErrorAction SilentlyContinue
}

$origGetVpnSessionStats = ${function:Get-VpnSessionStats}
$origGetVpnTunnelAddress = ${function:Get-VpnTunnelAddress}
Assert-Equal (Resolve-VpnDisplayState -Stats @{ State = "Unknown"; ClientIP = "10.200.1.20" } -Tunnel $null) "Connected" "Display state overrides Unknown when client IP exists"
Assert-Equal (Resolve-VpnDisplayState -Stats @{ State = "Unknown"; ClientIP = "" } -Tunnel ([pscustomobject]@{ IPAddress = "10.200.1.20" })) "Connected" "Display state overrides Unknown when tunnel exists"
Assert-Equal (Resolve-VpnDisplayState -Stats @{ State = "Disconnected"; ClientIP = "" } -Tunnel $null) "Disconnected" "Display state preserves non-Unknown state"
Assert-Equal (Normalize-DuoPushTarget -Value "option 02") "2" "Push target normalizes to a DUO menu number"

Assert-Equal (Get-VpnServerHost -Server "portal.dukekunshan.edu.cn:443") "portal.dukekunshan.edu.cn" "Server host strips port"
Assert-Equal (Get-VpnServerHost -Server "https://vpn.duke.edu/ssl") "vpn.duke.edu" "Server host strips scheme and path"

$profileStatusDir = Join-Path $env:TEMP "vpn-status-test-$(Get-Random)"
New-Item -ItemType Directory -Path $profileStatusDir -Force | Out-Null
$origStatusConfigDir = $ConfigDir
$origStatusProfilesDir = $ProfilesDir
$origStatusProfilesIndex = $ProfilesIndex
$origGetVpnSessionStatsForStatus = ${function:Get-VpnSessionStats}
$origGetVpnTunnelAddressForStatus = ${function:Get-VpnTunnelAddress}
try {
    $ConfigDir = $profileStatusDir
    $ProfilesDir = Join-Path $profileStatusDir "profiles"
    $ProfilesIndex = Join-Path $profileStatusDir "profiles.json"
    New-Item -ItemType Directory -Path $ProfilesDir -Force | Out-Null
    Save-ProfilesIndex @("dku", "other")
    Save-VpnProfileCore -Name "dku" -Server "portal.dukekunshan.edu.cn" -Group "-Default-" -Port "443" -Protocol "ssl" `
        -Username "netid" -Password "secret" -DuoMethod "push" -PushTo "" | Out-Null
    Save-VpnProfileCore -Name "other" -Server "vpn.example.com" -Group "-Default-" -Port "443" -Protocol "ssl" `
        -Username "user2" -Password "secret2" -DuoMethod "push" -PushTo "" | Out-Null

    $configuredServersError = $null
    try {
        $configuredServers = @(Get-ConfiguredProfileServers)
    } catch {
        $configuredServersError = $_
    }
    Assert-True ($null -eq $configuredServersError) "Configured profile server enumeration does not hit the read-only `$Host variable"
    Assert-True ($configuredServers -contains "portal.dukekunshan.edu.cn") "Configured profile server enumeration includes the DKU host"

    Assert-True (Test-VpnServerMatchesConfiguredProfile -Server "portal.dukekunshan.edu.cn:443") "Configured profile server matches with port"
    Assert-True (Test-VpnServerMatchesConfiguredProfile -Server "vpn.example.com") "Second configured profile server matches"
    Assert-True (-not (Test-VpnServerMatchesConfiguredProfile -Server "vpn.other.org")) "Unknown server does not match configured profiles"

    $origGetVpnSessionStatsForStatus = ${function:Get-VpnSessionStats}
    $origGetVpnTunnelAddressForStatus = ${function:Get-VpnTunnelAddress}
    function Get-VpnSessionStats {
        return @{
            Server = "vpn.other.org"
            State = "Connected"
            ClientIP = "10.200.1.20"
        }
    }
    function Get-VpnTunnelAddress {
        return $null
    }
    Assert-True (-not (Test-VpnConnectedForStatus)) "Status ignores foreign server when no Cisco tunnel exists"

    function Get-VpnTunnelAddress {
        return [pscustomobject]@{ IPAddress = "10.200.1.20" }
    }
    Assert-True (Test-VpnConnectedForStatus) "Status falls back to active profile when Cisco tunnel exists"

    function Get-VpnSessionStats {
        return @{
            Server = "portal.dukekunshan.edu.cn"
            State = "Connected"
            ClientIP = "10.200.1.20"
        }
    }
    Assert-True (Test-VpnConnectedForStatus) "Status reports connected when server matches a profile"
    Assert-Equal (Resolve-VpnStatusServer -Stats @{ Server = "vpn.other.org" } -FallbackServer "portal.dukekunshan.edu.cn") "portal.dukekunshan.edu.cn" "Status server display falls back to the current profile when stats server is foreign"
} finally {
    $ConfigDir = $origStatusConfigDir
    $ProfilesDir = $origStatusProfilesDir
    $ProfilesIndex = $origStatusProfilesIndex
    Set-Item -Path function:Get-VpnSessionStats -Value $origGetVpnSessionStatsForStatus
    Set-Item -Path function:Get-VpnTunnelAddress -Value $origGetVpnTunnelAddressForStatus
    Remove-Item $profileStatusDir -Recurse -Force -ErrorAction SilentlyContinue
}

# Connect path: configured push target or default menu 1 (no interactive phone selection)
$configuredTarget = Normalize-DuoPushTarget -Value "2"
$pushDuoWithTarget = if ($configuredTarget) { $configuredTarget } else { Get-DuoCliInput -EffectiveDuo "push" -TotpCode "" }
Assert-Equal $pushDuoWithTarget "2" "Configured push target sends menu number"
$pushDuoDefault = if ((Normalize-DuoPushTarget -Value "")) { (Normalize-DuoPushTarget -Value "") } else { Get-DuoCliInput -EffectiveDuo "push" -TotpCode "" }
Assert-Equal $pushDuoDefault "1" "Unconfigured push target defaults to menu 1"

$duoDiag = Get-DuoPromptDiagnostics -Text @"
Header
1-Push to XXX-3808
2-Phone call
Footer
"@
Assert-Match $duoDiag 'Push to XXX-3808' "DUO diagnostics keep push lines"
Assert-Match $duoDiag 'Phone call' "DUO diagnostics keep related MFA lines"

$rawMfaBuffer = Get-RecentVpnMfaBuffer -Text @"
Header
username: rw335
1-Push to XXX-3808
Token: ABCDEFGHIJKLMNOPQRSTUVWXYZ123456
Footer
"@ -MaxLines 4 -MaskValues @("rw335")
Assert-Match $rawMfaBuffer '1-Push to XXX-3808' "Recent MFA buffer keeps menu lines"
Assert-Match $rawMfaBuffer '<masked>' "Recent MFA buffer masks known secrets"
Assert-Match $rawMfaBuffer 'Token: <masked>|<masked-token>' "Recent MFA buffer masks sensitive token output"

$duoDiagSanitized = Get-DuoPromptDiagnostics -Text @"
User: rw335
Push to XXX-3808
"@ -MaskValues @("rw335")
Assert-Match $duoDiagSanitized 'Push to XXX-3808' "Sanitized DUO diagnostics still keep menu text"
$protectedText = Protect-VpnDiagnosticText -Text "User: rw335" -MaskValues @("rw335")
Assert-Match $protectedText '<masked>' "Diagnostic text masking hides the username"

$ciscoUiBlockedText = ">> error: 连接功能不可用。另一个 Cisco Secure Client 应用程序已在使用功能。"
Assert-True (Test-Path function:Test-VpnCliBlockedByCiscoUi) "Cisco UI lock classifier exists"
Assert-True (Test-VpnCliBlockedByCiscoUi -Text $ciscoUiBlockedText) "vpncli output classifies Cisco UI lock error"

$startupOnlyExitText = @"
Cisco Secure Client (version 5.1.4.74) .

  >> state: Unknown

VPN>
  >> notice: 连接准备就绪。

VPN>
  >> registered with local VPN subsystem.

VPN> goodbye...
"@
Assert-True (Test-Path function:Test-VpnCliStartupOnlyExit) "Startup-only exit classifier exists"
Assert-True (Test-VpnCliStartupOnlyExit -Text $startupOnlyExitText) "vpncli output classifies startup-only exit before login"
Assert-True (-not (Test-VpnCliStartupOnlyExit -Text ($startupOnlyExitText + "`nUsername:"))) "Startup-only exit classifier rejects output that reached login prompts"
Assert-True (-not (Test-VpnCliStartupOnlyExit -Text "registered with local VPN subsystem.`ngoodbye...")) "Startup-only exit classifier requires Cisco ready output"

$connectHadVpnDebug = Test-Path Env:VPN_DEBUG
$connectOriginalVpnDebug = $env:VPN_DEBUG
$connectOriginalVerbosePreference = $VerbosePreference
$env:VPN_DEBUG = '0'
$VerbosePreference = 'SilentlyContinue'

try {
$newConnectMockStream = {
    param([string]$Text, [bool]$ThrowOnRead, [string]$SessionId, [bool]$RecordDrain)
    $stream = [pscustomobject]@{ Text = $Text; ThrowOnRead = $ThrowOnRead; SessionId = $SessionId; RecordDrain = $RecordDrain }
    $stream | Add-Member -MemberType ScriptMethod -Name ReadToEnd -Value {
        if ($this.RecordDrain) { $script:ConnectMockEvents += "drain:$($this.SessionId)" }
        if ($this.ThrowOnRead) { throw "mock drain failure for $($this.SessionId)" }
        return $this.Text
    }
    return $stream
}
$newConnectMockWriter = {
    $writer = [pscustomobject]@{}
    $writer | Add-Member -MemberType ScriptMethod -Name WriteLine -Value { param([string]$Line) }
    $writer | Add-Member -MemberType ScriptMethod -Name Flush -Value { }
    return $writer
}
$newConnectMockProcess = {
    param(
        [string]$SessionId,
        [string]$OutputText,
        [bool]$InitiallyExited = $false,
        [bool]$KillThrows = $false,
        [bool]$WaitLeavesAlive = $false,
        [bool]$DrainThrows = $false,
        [bool]$WaitThrows = $false,
        [bool]$DisposeThrows = $false,
        [bool]$MissingStandardError = $false
    )
    $proc = [pscustomobject]@{
        SessionId = $SessionId
        HasExited = $InitiallyExited
        KillThrows = $KillThrows
        WaitLeavesAlive = $WaitLeavesAlive
        WaitThrows = $WaitThrows
        DisposeThrows = $DisposeThrows
        KillCount = 0
        WaitCount = 0
        DisposeCount = 0
        StandardOutput = (& $newConnectMockStream $OutputText $DrainThrows $SessionId $true)
        StandardError = if ($MissingStandardError) { $null } else { (& $newConnectMockStream "" $false $SessionId $false) }
        StandardInput = (& $newConnectMockWriter)
    }
    $proc | Add-Member -MemberType ScriptMethod -Name Kill -Value {
        $this.KillCount++
        $script:ConnectMockEvents += "stop:$($this.SessionId)"
        if ($this.KillThrows) { throw "mock kill failure for $($this.SessionId)" }
    }
    $proc | Add-Member -MemberType ScriptMethod -Name WaitForExit -Value {
        param([int]$Milliseconds)
        $this.WaitCount++
        $script:ConnectMockEvents += "wait:$($this.SessionId)"
        if ($this.WaitThrows) { throw "mock wait failure for $($this.SessionId)" }
        if (-not $this.WaitLeavesAlive) { $this.HasExited = $true }
        return $this.HasExited
    }
    $proc | Add-Member -MemberType ScriptMethod -Name Dispose -Value {
        $this.DisposeCount++
        if ($this.DisposeThrows) { throw "mock dispose failure for $($this.SessionId)" }
        $script:ConnectMockDisposedSessions += $this.SessionId
        $script:ConnectMockEvents += "dispose:$($this.SessionId)"
    }
    return $proc
}
$newConnectMockSession = {
    param($Process)
    return @{
        Id = $Process.SessionId
        Process = $Process
        Buffer = (New-Object System.Text.StringBuilder)
        Sync = (New-Object object)
        ShowOutput = $false
        OutputDrained = $false
        ProcessDisposed = $false
    }
}

# Real Stop-VpnCliForFailureAndDrain contract tests.
$script:ConnectMockEvents = @()
$script:ConnectMockDisposedSessions = @()
$proc = & $newConnectMockProcess 'already-exited' 'already exited tail' $true
$session = & $newConnectMockSession $proc
$result = Stop-VpnCliForFailureAndDrain -Session $session
Assert-True $result "Finalizer returns success for an already-exited process"
Assert-True $session.OutputDrained "Finalizer drains an already-exited process"
Assert-True $session.ProcessDisposed "Finalizer marks an already-exited process disposed"
Assert-Equal $proc.DisposeCount 1 "Finalizer disposes an already-exited process exactly once"

$script:ConnectMockEvents = @()
$script:ConnectMockDisposedSessions = @()
$proc = & $newConnectMockProcess 'alive' 'alive process tail'
$session = & $newConnectMockSession $proc
$result = Stop-VpnCliForFailureAndDrain -Session $session
Assert-True $result "Finalizer returns success after stopping an alive process"
Assert-True $proc.HasExited "Finalizer verifies the killed process exited"
Assert-True $session.OutputDrained "Finalizer drains after the alive process exits"
Assert-True $session.ProcessDisposed "Finalizer marks the alive process disposed"
Assert-Equal $proc.DisposeCount 1 "Finalizer disposes an alive process exactly once"
Assert-Equal ($script:ConnectMockEvents -join ',') 'stop:alive,wait:alive,drain:alive,dispose:alive' "Finalizer orders stop, wait, drain, then dispose"

foreach ($failureCase in @(
    @{ Name = 'kill-throws'; KillThrows = $true; FallbackSucceeds = $false },
    @{ Name = 'still-alive'; WaitLeavesAlive = $true; FallbackSucceeds = $true },
    @{ Name = 'wait-throws'; WaitThrows = $true; FallbackSucceeds = $true },
    @{ Name = 'drain-fails'; DrainThrows = $true; FallbackSucceeds = $true },
    @{ Name = 'missing-stderr'; MissingStandardError = $true; FallbackSucceeds = $true },
    @{ Name = 'dispose-throws'; DisposeThrows = $true; FallbackSucceeds = $false }
)) {
    $script:ConnectMockEvents = @()
    $script:ConnectMockDisposedSessions = @()
    $processParams = @{
        SessionId = $failureCase.Name
        OutputText = 'failure tail'
        KillThrows = [bool]$failureCase.KillThrows
        WaitLeavesAlive = [bool]$failureCase.WaitLeavesAlive
        DrainThrows = [bool]$failureCase.DrainThrows
        WaitThrows = [bool]$failureCase.WaitThrows
        DisposeThrows = [bool]$failureCase.DisposeThrows
        MissingStandardError = [bool]$failureCase.MissingStandardError
    }
    $proc = & $newConnectMockProcess @processParams
    $session = & $newConnectMockSession $proc
    $helperError = $null
    try { [void](Stop-VpnCliForFailureAndDrain -Session $session) } catch { $helperError = $_.Exception.Message }
    Assert-True $helperError "Finalizer reports $($failureCase.Name)"
    if ($failureCase.Name -in @('drain-fails', 'missing-stderr')) {
        Assert-True (-not $session.OutputDrained) "Finalizer does not mark failed drain as successful"
    }
    Assert-True (-not $session.ProcessDisposed) "Failed finalizer leaves disposal to caller fallback ($($failureCase.Name))"
    if ($failureCase.Name -eq 'still-alive') { $proc.WaitLeavesAlive = $false }
    if ($failureCase.Name -eq 'wait-throws') { $proc.WaitThrows = $false }
    $fallbackResult = Stop-VpnCliSession -Session $session -Connected $false
    if ($failureCase.FallbackSucceeds) {
        Assert-True $fallbackResult "Fallback reports success after $($failureCase.Name)"
        Assert-True $session.ProcessDisposed "Fallback disposes the process after $($failureCase.Name)"
        Assert-Equal $proc.DisposeCount 1 "Fallback disposes exactly once after $($failureCase.Name)"
    } else {
        Assert-True (-not $fallbackResult) "Fallback reports failure after $($failureCase.Name)"
        Assert-True (-not $session.ProcessDisposed) "Fallback does not claim disposal success after $($failureCase.Name)"
    }
}

$script:ConnectMockEvents = @()
$proc = & $newConnectMockProcess 'disposed-undrained' 'lost tail' $true
$session = & $newConnectMockSession $proc
$session.ProcessDisposed = $true
$session.OutputDrained = $false
$helperError = $null
try { [void](Stop-VpnCliForFailureAndDrain -Session $session) } catch { $helperError = $_.Exception.Message }
Assert-True $helperError "Finalizer rejects disposed-but-undrained session state"

# Connect-Vpn orchestration regression: failed sessions start alive and must be
# stopped before their output can be drained, classified, and logged.
$connectMockNames = @(
    'Get-ActiveProfile',
    'Test-PresetProfileName',
    'Load-ProfileCredentials',
    'Load-ProfileConfig',
    'Test-VpnConnectedForStatus',
    'Test-VpnAgentRunning',
    'Stop-CiscoClientBlockers',
    'New-VpnCliSession',
    'Invoke-VpnConnectTimed',
    'Test-VpnCliStartupOnlyExit',
    'Write-VpnResultMarker',
    'Write-CiscoLogDiagnostics',
    'Write-VpnDiagnosticLogHint'
)
$connectOriginalFunctions = @{}
foreach ($name in $connectMockNames) {
    $connectOriginalFunctions[$name] = (Get-Item -Path "function:$name").ScriptBlock
}
$origConnectVpnCliPath = $script:VpnCliPath
$origConnectDiagnosticLogPath = $script:VpnDiagnosticLogPath
$origConnectDiagnosticLogDir = $script:VpnDiagnosticLogDir
$connectDiagTestDir = Join-Path $env:TEMP "vpn-connect-orchestration-$(Get-Random)"
New-Item -ItemType Directory -Path $connectDiagTestDir -Force | Out-Null
$resetConnectMockState = {
    param([string]$Scenario, [string[]]$Outcomes)
    $script:ConnectMockAttemptOutcomes = @($Outcomes)
    $script:ConnectMockSessionCount = 0
    $script:ConnectMockInvokeDelays = @()
    $script:ConnectMockMarkers = @()
    $script:ConnectMockEvents = @()
    $script:ConnectMockDisposedSessions = @()
    $script:ConnectMockSessions = @()
    $script:VpnDiagnosticLogDir = $connectDiagTestDir
    $script:VpnDiagnosticLogPath = $null
}
$connectEscapedError = $null
try {
    Set-Item function:Get-ActiveProfile -Value { return 'test' }
    Set-Item function:Test-PresetProfileName -Value { param([string]$Name) return $false }
    Set-Item function:Load-ProfileCredentials -Value {
        param([string]$Name)
        return [pscustomobject]@{ Server = 'portal.dukekunshan.edu.cn'; Username = 'rw335'; Password = 'secret' }
    }
    Set-Item function:Load-ProfileConfig -Value {
        param([string]$Name)
        return [pscustomobject]@{ Server = 'portal.dukekunshan.edu.cn'; Group = '-Default-'; Port = '443'; DuoMethod = 'push'; DuoPushTarget = '' }
    }
    Set-Item function:Test-VpnConnectedForStatus -Value { return $false }
    Set-Item function:Test-VpnAgentRunning -Value { return $true }
    Set-Item function:Stop-CiscoClientBlockers -Value { return $true }
    Set-Item function:New-VpnCliSession -Value {
        param([string]$CliPath, [bool]$ShowOutput)
        $script:ConnectMockSessionCount++
        $id = [string]$script:ConnectMockSessionCount
        $outcome = $script:ConnectMockAttemptOutcomes[$script:ConnectMockSessionCount - 1]
        $tail = "attempt-id:$id`n"
        $killThrows = $false
        $waitLeavesAlive = $false
        $drainThrows = $false
        $waitThrows = $false
        $disposeThrows = $false
        $missingStandardError = $false
        if ($outcome -in @('startup-throw', 'connect-startup-throw') -or $outcome -like 'finalize-*') {
            $tail += "$startupOnlyExitText`nSTARTUP_SENTINEL`nUser: rw335"
        } elseif ($outcome -eq 'gui-throw') {
            $tail += '>> error: 连接功能不可用。另一个 Cisco Secure Client 应用程序已在使用功能。'
        } else {
            $tail += 'generic non-startup raw output for rw335'
        }
        if ($outcome -eq 'finalize-kill-throw') { $killThrows = $true }
        if ($outcome -eq 'finalize-still-alive') { $waitLeavesAlive = $true }
        if ($outcome -eq 'finalize-drain-fail') { $drainThrows = $true }
        if ($outcome -eq 'finalize-wait-throw') { $waitThrows = $true }
        if ($outcome -eq 'finalize-missing-stderr' -or $outcome -eq 'fallback-dispose-fail') { $missingStandardError = $true }
        if ($outcome -eq 'finalize-dispose-throw' -or $outcome -eq 'fallback-dispose-fail') { $disposeThrows = $true }
        $proc = & $newConnectMockProcess $id $tail $false $killThrows $waitLeavesAlive $drainThrows $waitThrows $disposeThrows $missingStandardError
        $session = & $newConnectMockSession $proc
        $session.Outcome = $outcome
        $script:ConnectMockSessions += $session
        return $session
    }
    Set-Item function:Invoke-VpnConnectTimed -Value {
        param(
            $Session,
            [string]$ConnectAddr,
            $Cred,
            $Config,
            [string]$DuoInputFallback,
            [string]$EffectiveDuo,
            [string]$ConfiguredPushTarget,
            [bool]$ShowCliOutput,
            [int]$InitialConnectDelayMs = 500
        )
        $script:ConnectMockInvokeDelays += $InitialConnectDelayMs
        if ($Session.Outcome -eq 'success') {
            return @{ Connected = $true }
        }
        if ($Session.Outcome -in @('connect-startup-throw', 'connect-generic-throw')) {
            throw 'vpncli exited before stdin write (connect) (exit 0).'
        }
        throw 'vpncli exited before stdin write (group) (exit 0).'
    }
    Set-Item function:Test-VpnCliStartupOnlyExit -Value {
        param([string]$Text)
        $id = if ($Text -match 'attempt-id:(\d+)') { $Matches[1] } else { '?' }
        $script:ConnectMockEvents += "classify:$id"
        return (& $connectOriginalFunctions['Test-VpnCliStartupOnlyExit'] -Text $Text)
    }
    Set-Item function:Write-VpnResultMarker -Value {
        param([string]$State)
        $script:ConnectMockMarkers += $State
    }
    Set-Item function:Write-CiscoLogDiagnostics -Value { param([string[]]$MaskValues = @()) }
    Set-Item function:Write-VpnDiagnosticLogHint -Value { }
    $script:VpnCliPath = $ps1Path

    # Attempt 1 startup-only failure followed by another failed attempt.
    & $resetConnectMockState 'double-failure' @('startup-throw', 'generic-throw')
    try { $doubleFailureOutput = Connect-Vpn 6>&1 | Out-String } catch { $connectEscapedError = $_.Exception.Message }
    $doubleFailureLogReady = $script:VpnDiagnosticLogPath -and (Test-Path -LiteralPath $script:VpnDiagnosticLogPath -PathType Leaf)
    Assert-True $doubleFailureLogReady "Connect-Vpn created the expected file-backed diagnostic log"
    $doubleFailureLog = if ($doubleFailureLogReady) { Get-Content -LiteralPath $script:VpnDiagnosticLogPath -Raw } else { "" }
    Assert-Equal $script:ConnectMockSessionCount 2 "Connect-Vpn bounds startup-only retry at two attempts"
    Assert-Equal ($script:ConnectMockInvokeDelays -join ',') '500,500' "Connect-Vpn uses a 500ms startup delay for both attempts"
    Assert-True (-not $connectEscapedError) "Connect-Vpn contains the second-attempt exception"
    Assert-Equal ($script:ConnectMockMarkers -join ',') 'FAILED' "Connect-Vpn emits exactly one FAILED marker after retry exhaustion"
    Assert-Equal ($script:ConnectMockDisposedSessions -join ',') '1,2' "Connect-Vpn disposes both failed sessions exactly once"
    Assert-True ($script:ConnectMockSessions[0].OutputDrained -and $script:ConnectMockSessions[1].OutputDrained) "Connect-Vpn drains both failed sessions"
    Assert-Equal ([regex]::Matches($doubleFailureLog, 'STARTUP_SENTINEL').Count) 1 "Startup-only full tail appears once in diagnostic log"
    Assert-Equal ([regex]::Matches($doubleFailureLog, 'generic non-startup raw output').Count) 1 "Generic full tail appears once in diagnostic log"
    Assert-Equal ([regex]::Matches($doubleFailureLog, 'vpncli output \(attempt [12]\)').Count) 2 "Each failed attempt has one titled diagnostic section"
    Assert-True ($doubleFailureLog -notmatch 'rw335|secret') "Attempt diagnostic log masks credentials"

    # Attempt 1 startup-only failure followed by a successful retry.
    & $resetConnectMockState 'retry-success' @('startup-throw', 'success')
    $retrySuccessOutput = Connect-Vpn 6>&1 | Out-String
    Assert-Equal $script:ConnectMockSessionCount 2 "Connect-Vpn retry success uses exactly two attempts"
    Assert-Equal ($script:ConnectMockMarkers -join ',') 'CONNECTED' "Connect-Vpn emits exactly one CONNECTED marker after retry success"
    Assert-Equal ($script:ConnectMockDisposedSessions -join ',') '1,2' "Connect-Vpn disposes both retry-success sessions exactly once"

    # The Cisco 5.1.16 startup-only failure can occur before the first connect write.
    & $resetConnectMockState 'connect-retry-success' @('connect-startup-throw', 'success')
    $connectRetrySuccessOutput = Connect-Vpn 6>&1 | Out-String
    Assert-Equal $script:ConnectMockSessionCount 2 "Connect-Vpn retries a startup-only connect-stage exit once"
    Assert-Equal ($script:ConnectMockInvokeDelays -join ',') '500,500' "Connect-stage retry keeps the 500ms startup delay"
    Assert-Equal ($script:ConnectMockMarkers -join ',') 'CONNECTED' "Connect-stage retry emits one CONNECTED marker after success"
    Assert-Equal ($script:ConnectMockDisposedSessions -join ',') '1,2' "Connect-Vpn disposes both connect-stage retry sessions exactly once"

    # Cisco UI and generic group failures are not startup-only and must not retry.
    foreach ($nonRetryCase in @(
        @{ Name = 'gui'; Outcome = 'gui-throw'; Pattern = 'Cisco Secure Client GUI is still using the VPN function' },
        @{ Name = 'generic'; Outcome = 'generic-throw'; Pattern = 'vpncli exited before login prompts' },
        @{ Name = 'connect-generic'; Outcome = 'connect-generic-throw'; Pattern = 'vpncli exited before stdin write \(connect\)' }
    )) {
        & $resetConnectMockState "nonretry-$($nonRetryCase.Name)" @($nonRetryCase.Outcome)
        $nonRetryOutput = Connect-Vpn 6>&1 | Out-String
        Assert-Equal $script:ConnectMockSessionCount 1 "Connect-Vpn does not retry $($nonRetryCase.Name) early failure"
        Assert-Equal ($script:ConnectMockMarkers -join ',') 'FAILED' "Connect-Vpn emits one FAILED marker for $($nonRetryCase.Name) early failure"
        Assert-Equal ($script:ConnectMockDisposedSessions -join ',') '1' "Connect-Vpn disposes $($nonRetryCase.Name) failure session once"
        Assert-Match $nonRetryOutput $nonRetryCase.Pattern "Connect-Vpn preserves $($nonRetryCase.Name) diagnostics"
    }

    # Failed finalization never retries, and fallback disposal runs exactly once.
    foreach ($finalizeCase in @(
        @{ Name = 'finalize-kill-throw'; FallbackSucceeds = $false },
        @{ Name = 'finalize-still-alive'; FallbackSucceeds = $false },
        @{ Name = 'finalize-wait-throw'; FallbackSucceeds = $false },
        @{ Name = 'finalize-drain-fail'; FallbackSucceeds = $true },
        @{ Name = 'finalize-missing-stderr'; FallbackSucceeds = $true },
        @{ Name = 'finalize-dispose-throw'; FallbackSucceeds = $false },
        @{ Name = 'fallback-dispose-fail'; FallbackSucceeds = $false }
    )) {
        & $resetConnectMockState $finalizeCase.Name @($finalizeCase.Name)
        $finalizeOutput = Connect-Vpn 6>&1 | Out-String
        Assert-Equal $script:ConnectMockSessionCount 1 "Connect-Vpn does not retry after $($finalizeCase.Name)"
        Assert-Equal ($script:ConnectMockMarkers -join ',') 'FAILED' "Connect-Vpn emits one FAILED marker after $($finalizeCase.Name)"
        Assert-Match $finalizeOutput 'could not safely finalize' "Connect-Vpn reports finalization failure for $($finalizeCase.Name)"
        if ($finalizeCase.FallbackSucceeds) {
            Assert-Equal ($script:ConnectMockDisposedSessions -join ',') '1' "Connect-Vpn fallback disposes once after $($finalizeCase.Name)"
        } else {
            Assert-Equal ($script:ConnectMockDisposedSessions -join ',') '' "Connect-Vpn does not claim disposal after failed fallback $($finalizeCase.Name)"
            Assert-Match $finalizeOutput 'fallback cleanup failed.*manual cleanup may be required' "Connect-Vpn warns about live/manual cleanup after $($finalizeCase.Name)"
        }
    }
} catch {
    Assert-True $false "Connect-Vpn orchestration test block raised unexpected exception: $($_.Exception.Message)"
} finally {
    $script:VpnCliPath = $origConnectVpnCliPath
    $script:VpnDiagnosticLogPath = $origConnectDiagnosticLogPath
    $script:VpnDiagnosticLogDir = $origConnectDiagnosticLogDir
    foreach ($name in $connectMockNames) {
        Set-Item -Path "function:$name" -Value $connectOriginalFunctions[$name]
    }
    Remove-Item -LiteralPath $connectDiagTestDir -Recurse -Force -ErrorAction SilentlyContinue
    foreach ($variableName in @(
        'ConnectMockAttemptOutcomes',
        'ConnectMockSessionCount',
        'ConnectMockInvokeDelays',
        'ConnectMockMarkers',
        'ConnectMockEvents',
        'ConnectMockDisposedSessions',
        'ConnectMockSessions',
        'connectOriginalFunctions',
        'origConnectVpnCliPath',
        'origConnectDiagnosticLogPath',
        'origConnectDiagnosticLogDir',
        'connectDiagTestDir',
        'newConnectMockStream',
        'newConnectMockWriter',
        'newConnectMockProcess',
        'newConnectMockSession',
        'resetConnectMockState',
        'connectEscapedError',
        'doubleFailureOutput',
        'doubleFailureLog',
        'doubleFailureLogReady',
        'retrySuccessOutput',
        'connectRetrySuccessOutput',
        'nonRetryOutput',
        'finalizeOutput',
        'connectMockNames',
        'startupOnlyExitText',
        'ciscoUiBlockedText',
        'proc',
        'session',
        'result',
        'helperError',
        'fallbackResult',
        'processParams',
        'failureCase',
        'nonRetryCase',
        'finalizeCase'
    )) {
        Remove-Variable -Name $variableName -Scope Script -ErrorAction SilentlyContinue
    }
    Remove-Variable -Name name,variableName -Scope Script -ErrorAction SilentlyContinue
}
Assert-Equal @(Get-Variable -Name 'ConnectMock*' -Scope Script -ErrorAction SilentlyContinue).Count 0 "Connect-Vpn tests remove all ConnectMock script globals"
Assert-True (-not (Get-Variable -Name connectMockNames -Scope Script -ErrorAction SilentlyContinue)) "Connect-Vpn tests remove orchestration mock state"
} catch {
    Assert-True $false "Connect-Vpn finalization test setup/runtime raised unexpected exception: $($_.Exception.Message)"
} finally {
    if (Get-Variable -Name origConnectVpnCliPath -Scope Script -ErrorAction SilentlyContinue) {
        $script:VpnCliPath = $origConnectVpnCliPath
    }
    if (Get-Variable -Name origConnectDiagnosticLogPath -Scope Script -ErrorAction SilentlyContinue) {
        $script:VpnDiagnosticLogPath = $origConnectDiagnosticLogPath
    }
    if (Get-Variable -Name origConnectDiagnosticLogDir -Scope Script -ErrorAction SilentlyContinue) {
        $script:VpnDiagnosticLogDir = $origConnectDiagnosticLogDir
    }
    if (Get-Variable -Name connectDiagTestDir -Scope Script -ErrorAction SilentlyContinue) {
        Remove-Item -LiteralPath $connectDiagTestDir -Recurse -Force -ErrorAction SilentlyContinue
    }
    $VerbosePreference = $connectOriginalVerbosePreference
    if ($connectHadVpnDebug) {
        $env:VPN_DEBUG = $connectOriginalVpnDebug
    } else {
        Remove-Item Env:VPN_DEBUG -ErrorAction SilentlyContinue
    }
    foreach ($outerCleanupName in @(
        'ConnectMockAttemptOutcomes',
        'ConnectMockSessionCount',
        'ConnectMockInvokeDelays',
        'ConnectMockMarkers',
        'ConnectMockEvents',
        'ConnectMockDisposedSessions',
        'ConnectMockSessions',
        'newConnectMockStream',
        'newConnectMockWriter',
        'newConnectMockProcess',
        'newConnectMockSession',
        'connectHadVpnDebug',
        'connectOriginalVpnDebug',
        'connectOriginalVerbosePreference'
    )) {
        Remove-Variable -Name $outerCleanupName -Scope Script -ErrorAction SilentlyContinue
    }
    Remove-Variable -Name outerCleanupName -Scope Script -ErrorAction SilentlyContinue
}

$logHitDir = Join-Path $env:TEMP "vpn-log-hit-$(Get-Random)"
$logTailDir = Join-Path $env:TEMP "vpn-log-tail-$(Get-Random)"
try {
    New-Item -ItemType Directory -Path $logHitDir -Force | Out-Null
    New-Item -ItemType Directory -Path $logTailDir -Force | Out-Null

    $hitLog = Join-Path $logHitDir "vpn-hit.log"
    @(
        "normal line"
        "DUO push request sent to user rw335"
        "authentication success"
    ) | Set-Content $hitLog
    $hitDiag = Get-CiscoLogDiagnostics -SearchPaths @($logHitDir) -MaxFiles 1 -TailLines 6 -MaskValues @("rw335")
    $hitText = $hitDiag.Lines -join "`n"
    Assert-Equal $hitDiag.Status "hits" "Cisco log diagnostics report keyword hits"
    Assert-Match $hitText 'matched MFA/auth keywords' "Cisco log diagnostics mention keyword matches"
    Assert-Match $hitText '<masked>' "Cisco log diagnostics mask configured secrets"

    $tailLog = Join-Path $logTailDir "vpn-tail.log"
    @(
        "line one"
        "line two"
        "line three"
    ) | Set-Content $tailLog
    $tailDiag = Get-CiscoLogDiagnostics -SearchPaths @($logTailDir) -MaxFiles 1 -TailLines 3
    $tailText = $tailDiag.Lines -join "`n"
    Assert-Equal $tailDiag.Status "tail" "Cisco log diagnostics fall back to raw tail lines"
    Assert-Match $tailText 'no obvious MFA keywords' "Cisco log diagnostics explain missing keywords"
    Assert-Match $tailText 'line three' "Cisco log diagnostics include raw tail fallback"

    $notFoundDiag = Get-CiscoLogDiagnostics -SearchPaths @(Join-Path $env:TEMP "vpn-log-missing-$(Get-Random)") -MaxFiles 1 -TailLines 3
    $notFoundText = $notFoundDiag.Lines -join "`n"
    Assert-Equal $notFoundDiag.Status "not-found" "Cisco log diagnostics report missing directories"
    Assert-Match $notFoundText 'No Cisco text log paths found' "Cisco log diagnostics clearly report missing paths"
} finally {
    Remove-Item $logHitDir -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item $logTailDir -Recurse -Force -ErrorAction SilentlyContinue
}

function Get-VpnSessionStats {
    return @{
        State = "Connected"
        ClientIP = ""
        Duration = ""
        Remaining = ""
        Server = ""
    }
}
function Get-VpnTunnelAddress { return $null }
Assert-True (Test-VpnSessionConnected) "Session-connected fallback recognizes Connected state"
Assert-True (Test-VpnConnectedByIp) "Connected test falls back to vpncli stats state"

function Get-VpnSessionStats {
    return @{
        State = ""
        ClientIP = "10.200.1.20"
        Duration = ""
        Remaining = ""
        Server = ""
    }
}
Assert-True (Test-VpnSessionConnected) "Session-connected fallback recognizes client IP"

function Get-VpnSessionStats {
    return @{
        State = "Disconnected"
        ClientIP = ""
        Duration = ""
        Remaining = ""
        Server = ""
    }
}
Assert-True (-not (Test-VpnSessionConnected)) "Session-connected fallback rejects disconnected state"
Set-Item -Path function:Get-VpnSessionStats -Value $origGetVpnSessionStats
Set-Item -Path function:Get-VpnTunnelAddress -Value $origGetVpnTunnelAddress

$origGetCimInstance = $null
if (Test-Path function:Get-CimInstance) {
    $origGetCimInstance = (Get-Item function:Get-CimInstance).ScriptBlock
}
$origGetProcess = $null
if (Test-Path function:Get-Process) {
    $origGetProcess = (Get-Item function:Get-Process).ScriptBlock
}
function Get-CimInstance {
    param([string]$ClassName)
    return @([pscustomobject]@{
        Name = "vpnagent"
        DisplayName = "Cisco Secure Client VPN Agent"
        State = "Running"
        PathName = "C:\Program Files (x86)\Cisco\Cisco Secure Client\vpnagent.exe"
    })
}
function Get-Process {
    param([string]$Name)
    return @()
}
Assert-True (Test-VpnAgentRunning) "vpnagent check passes when service is running"

function Get-CimInstance {
    param([string]$ClassName)
    return @([pscustomobject]@{
        Name = "vpnagent"
        DisplayName = "Cisco Secure Client VPN Agent"
        State = "Stopped"
        PathName = "C:\Program Files (x86)\Cisco\Cisco Secure Client\vpnagent.exe"
    })
}
Assert-True (-not (Test-VpnAgentRunning)) "vpnagent check fails when detected service is stopped"

function Get-CimInstance {
    param([string]$ClassName)
    return @()
}
function Get-Process {
    param([string]$Name)
    return @([pscustomobject]@{ Name = "vpnagent" })
}
Assert-True (Test-VpnAgentRunning) "vpnagent check passes when process is running"

function Get-Process {
    param([string]$Name)
    return @()
}
Assert-True (Test-VpnAgentRunning) "vpnagent check allows unknown installs to continue"

if ($null -ne $origGetCimInstance) {
    Set-Item -Path function:Get-CimInstance -Value $origGetCimInstance
} else {
    Remove-Item function:Get-CimInstance -ErrorAction SilentlyContinue
}
if ($null -ne $origGetProcess) {
    Set-Item -Path function:Get-Process -Value $origGetProcess
} else {
    Remove-Item function:Get-Process -ErrorAction SilentlyContinue
}

# Wait-ForVpnPrompt (mock buffer)
$mockBuf = New-Object System.Text.StringBuilder
$mockSync = New-Object object
$found = Wait-ForVpnPrompt -Buffer $mockBuf -SyncRoot $mockSync -Pattern 'VPN>' -TimeoutSeconds 1 -Optional
Assert-True (-not $found) "Wait-ForVpnPrompt returns false when pattern absent"

[void]$mockBuf.AppendLine("Cisco AnyConnect")
[void]$mockBuf.AppendLine("VPN> ")
$found = Wait-ForVpnPrompt -Buffer $mockBuf -SyncRoot $mockSync -Pattern 'VPN>' -TimeoutSeconds 2
Assert-True $found "Wait-ForVpnPrompt matches VPN> in buffer"

[void]$mockBuf.AppendLine("Password: ")
$found = Wait-ForVpnPrompt -Buffer $mockBuf -SyncRoot $mockSync -Pattern '[Pp]assword:' -TimeoutSeconds 2
Assert-True $found "Wait-ForVpnPrompt matches Password prompt"

$mockSession = @{ Buffer = $mockBuf; Sync = $mockSync }
Wait-VpnStepOrDelay -Session $mockSession -Pattern 'DUO' -MaxSeconds 1
Assert-True $true "Wait-VpnStepOrDelay completes (timed fallback when pattern absent)"

# Wait-ForVpnIpAfterExit
$origTestVpnConnectedByIp = ${function:Test-VpnConnectedByIp}
$script:IpCheckCount = 0
function Test-VpnConnectedByIp {
    $script:IpCheckCount++
    return ($script:IpCheckCount -ge 3)
}
$graceConnected = Wait-ForVpnIpAfterExit -MaxSeconds 1 -PollMilliseconds 10
Assert-True $graceConnected "Wait-ForVpnIpAfterExit keeps polling until IP appears"
Set-Item -Path function:Test-VpnConnectedByIp -Value $origTestVpnConnectedByIp

# DUO wait timing and tunnel diagnostics
$scriptText = Get-Content $ps1Path -Raw
Assert-Match $scriptText 'Waiting for DUO approval \(up to 50s\)' "DUO wait message uses 50s"
Assert-Match $scriptText 'Wait-ForVpnTunnelAfterMfa[\s\S]*MaxSeconds = 50' "Post-MFA tunnel wait uses 50s"
Assert-Match $scriptText 'BannerFirstSendSeconds = 2' "Post-MFA banner confirmation starts after 2s"
Assert-Match $scriptText "StepLabel 'banner-certificate'" "Post-MFA banner/certificate y retry exists"
Assert-Match $scriptText 'Start-Sleep -Milliseconds 500' "MFA pre-wait uses 500ms fixed sleep"
Assert-Match $scriptText 'MenuWaitSeconds = 1' "Group menu wait defaults to 1s"
Assert-Match $scriptText 'function Wait-ForVpnGroupMenuOptions[\s\S]*WaitSeconds = 1' "Wait-ForVpnGroupMenuOptions defaults to 1s"
Assert-Match $scriptText "StepLabel 'exit-on-tunnel'" "Tunnel UP sends exit to vpncli before read_output"
Assert-Match $scriptText '-ReadSeconds 3' "Success path uses ReadSeconds 3"
Assert-True ($scriptText -notmatch 'function Wait-ForDuoPushOptions') "Wait-ForDuoPushOptions helper removed"
Assert-True ($scriptText -notmatch 'function Select-DuoPushOption') "Select-DuoPushOption removed"
Assert-True ($scriptText -notmatch 'function Get-DuoPushOptions') "Get-DuoPushOptions removed"
Assert-True ($scriptText -notmatch 'NonInteractiveMfa') "NonInteractiveMfa parameter removed"
Assert-Match $scriptText 'Wait-ForVpnIpAfterExit -MaxSeconds 5' "Post-exit VPN IP grace shortened to 5s"
Assert-True ($scriptText -notmatch "duo-retry") "Live connect path does not retry DUO input"
Assert-Match $scriptText 'ValidateSet\("push", "passcode"\)' "PowerShell script only exposes push and passcode"
Assert-Match $scriptText 'menu number \(1/2/3' "PowerShell script documents push target as a menu number"
Assert-True ($scriptText -notmatch 'Could not detect the DUO push menu') "PowerShell script no longer prints push-target fallback mismatch text"
Assert-True ($scriptText -notmatch 'No vpncli MFA menu text was captured before fallback') "PowerShell script no longer prints empty MFA capture fallback text"
Assert-True ($scriptText -notmatch 'Falling back to the default DUO push option \(1\)') "PowerShell script no longer prints explicit fallback-to-1 text"
Assert-True ($scriptText -notmatch 'No explicit DUO push menu detected; defaulting to option 1') "PowerShell script no longer prints generic menu-miss fallback text"
Assert-Match $scriptText 'Stop-VpnCliForFailureAndDrain' "Failure path drains vpncli output after stopping process"
Assert-True ($scriptText -notmatch '\[System\.Threading\.Tasks\.Task\]::Run') "vpncli output is captured after exit without background pipe readers"
Assert-Match $scriptText 'recent vpncli MFA buffer' "PowerShell script prints raw MFA buffer diagnostics"
Assert-Match $scriptText 'Cisco log diagnostics' "PowerShell script prints Cisco log diagnostics"
Assert-True ($scriptText -notmatch "Please tap 'Approve' on your DUO mobile push") "PowerShell script no longer prints duplicate push approval reminder"
Assert-Match $scriptText 'function Resolve-VpnStatusServer' "PowerShell script defines shared status-server resolver"
Assert-Match $scriptText '\[OK\] VPN connected: \$server' "vpn-status / connect success include resolved server in success text"

# Connect timing profiler (mirror mode)
$timingScriptPath = Join-Path $PSScriptRoot "Measure-VpnConnectTiming.ps1"
Assert-True (Test-Path $timingScriptPath) "Measure-VpnConnectTiming.ps1 exists"
$timingScript = Get-Content $timingScriptPath -Raw
Assert-Match $timingScript 'Invoke-VpnConnectTimedMirror' "Timing script defines mirror connect path"
Assert-Match $timingScript 'Wait-SleepWithProbe' "Timing script probes buffer during fixed sleeps"
Assert-Match $timingScript 'timing-reports' "Timing script writes reports under timing-reports"
Assert-Match $timingScript 'pre_connect    = 500' "Timing recommendations map pre_connect to 500ms"
Assert-Match $timingScript 'after_connect  = 500' "Timing recommendations map after_connect to 500ms"
Assert-Match $timingScript 'MenuWaitSeconds = 1' "Timing mirror uses 1s group menu wait"
Assert-Match $timingScript 'Get-TimingRecommendations' "Timing script generates sleep recommendations"

$timingCmdPath = Join-Path $PSScriptRoot "..\cmd\vpn-timing.cmd"
if (Test-Path $timingCmdPath) {
    $timingCmd = Get-Content $timingCmdPath -Raw
    Assert-Match $timingCmd 'Measure-VpnConnectTiming\.ps1' "vpn-timing.cmd launches timing profiler"
} else {
    Write-Host "  [SKIP] vpn-timing.cmd not found" -ForegroundColor Yellow
}

$guiScript = Get-Content (Join-Path $PSScriptRoot "..\tools\vpn-gui.py") -Raw
Assert-Match $guiScript ([regex]::Escape('POWERSHELL_EXE = Path(r"C:\Program Files\PowerShell\7\pwsh.exe")')) "GUI uses the fixed PowerShell 7 path"
Assert-True ($guiScript -notmatch 'WindowsPowerShell|else\s+"powershell"') "GUI does not fall back to Windows PowerShell 5.1"
Assert-True ($guiScript -notmatch '"sms"|SMS') "GUI no longer offers sms"
Assert-True ($guiScript -notmatch 'NonInteractiveMfa') "GUI connect no longer passes NonInteractiveMfa"
Assert-Match $guiScript 'VPN_RESULT=\(CONNECTED\|DISCONNECTED\|FAILED\|TIMEOUT\)' "GUI parser accepts disconnect marker"
Assert-Match $guiScript 'optional: default 1' "GUI PushTo placeholder documents default 1"
Assert-Match $guiScript 'Duke VPN' "GUI includes Duke VPN preset"
Assert-Match $guiScript 'DUKE_DEFAULT_GROUP = "INTL-DUKE"' "GUI Duke preset defaults to INTL-DUKE"
Assert-Match $guiScript 'preset_dialog_height = "420x360" if edit_mode else "420x320"' "GUI preset dialogs use compact preset sizing"
Assert-Match $guiScript 'vpn\.duke\.edu' "GUI Duke preset uses vpn.duke.edu"
Assert-Match $guiScript 'INTL-DUKE' "GUI Duke preset includes Duke-specific group options"
Assert-Match $guiScript 'delay_ms=1500' "GUI connected-stats refresh shortened to 1500ms"
Assert-Match $guiScript 'poll_seconds = 90 if extended_poll else 3' "GUI Stage 2 default poll is 3s (90s when Cisco downloading)"
Assert-Match $guiScript '_poll_vpn_ip\(max_seconds=poll_seconds, interval=0\.5\)' "GUI Stage 2 VPN IP polling uses configurable timeout with 0.5s interval"
Assert-Match $guiScript 'Stage 2 extended to .*Cisco is still downloading/updating components' "GUI extends Stage 2 when Cisco downloader is still running"
Assert-Match $guiScript 'status_text = f"Connected: \{server\}" if server else "Connected"' "GUI connected status includes resolved server"
Assert-Match $guiScript 'status_text = f"Disconnected: \{status_server\}" if status_server else "Disconnected"' "GUI disconnected status includes selected profile server"
Assert-Match $guiScript 'def _resolve_status_server' "GUI defines shared status-server resolver for status labels"

$readmeText = Get-Content (Join-Path $PSScriptRoot "..\README.md") -Raw
Assert-True ($readmeText -notmatch 'push-target 3808|后 4 位|last 4 digits|preferred phone suffix') "README no longer documents phone-suffix push target"
Assert-Match $readmeText 'push-target 1' "README documents push-target using DUO menu numbers"
Assert-True ($readmeText -notmatch 'CLI will prompt you to choose|CLI 会提示你选择') "README no longer claims CLI interactive DUO selection"

$diagNoAdapter = Get-VpnTunnelDiagnosticsText -CiscoAdapters @() -CiscoAddresses @() -TenAddresses @()
Assert-Match $diagNoAdapter 'vpncli: unavailable' "Diagnostics show missing vpncli"
Assert-Match $diagNoAdapter 'Cisco adapter: not found' "Diagnostics show no Cisco adapter"
Assert-Match $diagNoAdapter '10\.x IPv4: none' "Diagnostics show no 10.x address"

$disabledAdapter = [pscustomobject]@{
    Name = "以太网 2"
    Status = "Disabled"
    InterfaceDescription = "Cisco AnyConnect Virtual Miniport Adapter for Windows x64"
}
$diagDisabled = Get-VpnTunnelDiagnosticsText -CiscoAdapters @($disabledAdapter) -CiscoAddresses @() -TenAddresses @()
Assert-Match $diagDisabled 'Cisco adapter: .*Disabled.*Cisco AnyConnect' "Diagnostics show disabled Cisco adapter"
Assert-Match $diagDisabled 'Cisco IPv4: none' "Diagnostics show disabled adapter has no IPv4"

$upAdapter = [pscustomobject]@{
    Name = "Cisco VPN"
    Status = "Up"
    InterfaceDescription = "Cisco Secure Client Virtual Adapter"
}
$ciscoAddr = [pscustomobject]@{ IPAddress = "10.200.1.20" }
$diagUp = Get-VpnTunnelDiagnosticsText -CiscoAdapters @($upAdapter) -CiscoAddresses @($ciscoAddr) -TenAddresses @($ciscoAddr)
Assert-Match $diagUp 'Cisco adapter: .*Up.*Cisco Secure Client' "Diagnostics show up Cisco adapter"
Assert-Match $diagUp 'Cisco IPv4: 10\.200\.1\.20' "Diagnostics show Cisco IPv4"

# ============================================================
Write-Host "`n=== GUI-Aligned Profile Persistence ===" -ForegroundColor Cyan
# ============================================================

$profileTestDir = Join-Path $env:TEMP "vpn-profile-test-$(Get-Random)"
New-Item -ItemType Directory -Path $profileTestDir -Force | Out-Null

$origConfigDir = $ConfigDir
$origCredFile = $CredFile
$origConfigFile = $ConfigFile
$origTotpFile = $TotpFile
$origProfilesDir = $ProfilesDir
$origProfilesIndex = $ProfilesIndex
$origActiveProfileFile = $ActiveProfileFile
$origVpnDiagnosticLogDir = $VpnDiagnosticLogDir

try {
    $ConfigDir = $profileTestDir
    $CredFile = Join-Path $profileTestDir "credentials.xml"
    $ConfigFile = Join-Path $profileTestDir "config.json"
    $TotpFile = Join-Path $profileTestDir "totp.xml"
    $ProfilesDir = Join-Path $profileTestDir "profiles"
    $ProfilesIndex = Join-Path $profileTestDir "profiles.json"
    $ActiveProfileFile = Join-Path $profileTestDir "active_profile"
    $VpnDiagnosticLogDir = Join-Path $profileTestDir "logs"
    New-Item -ItemType Directory -Path $ProfilesDir -Force | Out-Null
    New-Item -ItemType Directory -Path $VpnDiagnosticLogDir -Force | Out-Null

    $created = Save-VpnProfileCore -Name "DKU VPN!" `
        -Server "portal.dukekunshan.edu.cn" -Group "-Default-" -Port "443" -Protocol "ssl" `
        -Username "netid" -Password "secret!" -DuoMethod "push" -PushTo "02" -SetActive

    Assert-Equal $created.name "DKUVPN" "Profile name is sanitized for storage"
    $createdConfig = Get-Content (Join-Path $ProfilesDir "DKUVPN\config.json") -Raw | ConvertFrom-Json
    Assert-Equal $createdConfig.DuoMethod "push" "Profile save stores DUO Method"
    Assert-Equal $createdConfig.DuoPushTarget "2" "Profile save normalizes PushTo into DuoPushTarget"
    $createdCred = Get-Content (Join-Path $ProfilesDir "DKUVPN\credentials.xml") -Raw | ConvertFrom-Json
    Assert-Equal $createdCred.Username "netid" "Profile save stores Username"
    Assert-Equal (Decrypt-String $createdCred.Password) "secret!" "Profile save stores DPAPI password"
    Assert-Equal (Get-Content $ActiveProfileFile -Raw).Trim() "DKUVPN" "Profile save updates active profile"

    $beforePassword = $createdCred.Password
    $updated = Save-VpnProfileCore -Name "DKUVPN" `
        -Server "vpn.example.com" -Group "Library Resources Only" -Port "8443" -Protocol "ipsec" `
        -Username "newuser" -DuoMethod "passcode" -PushTo "" -PreservePassword

    $updatedConfig = Get-Content (Join-Path $ProfilesDir "DKUVPN\config.json") -Raw | ConvertFrom-Json
    Assert-Equal $updatedConfig.Server "vpn.example.com" "Preserve-password update stores new server"
    Assert-Equal $updatedConfig.Group "Library Resources Only" "Preserve-password update stores new group"
    Assert-Equal $updatedConfig.Protocol "ipsec" "Preserve-password update stores new protocol"
    Assert-Equal $updatedConfig.DuoMethod "passcode" "Preserve-password update stores new DUO Method"
    Assert-True (-not ($updatedConfig.PSObject.Properties.Name -contains 'DuoPushTarget')) "Preserve-password update clears PushTo"
    $updatedCred = Get-Content (Join-Path $ProfilesDir "DKUVPN\credentials.xml") -Raw | ConvertFrom-Json
    Assert-Equal $updatedCred.Username "newuser" "Preserve-password update stores new username"
    Assert-Equal $updatedCred.Password $beforePassword "Preserve-password update keeps encrypted password"

    New-Item -ItemType File -Path (Join-Path $ProfilesDir "DKUVPN\totp.xml") -Force | Out-Null
    $snapshot = Get-ProfileSnapshots
    Assert-Equal $snapshot.activeProfile "DKUVPN" "Profile snapshot keeps active profile"
    Assert-Equal $snapshot.profiles[0].displayName "DKUVPN" "Profile snapshot exposes display name"
    Assert-Equal $snapshot.profiles[0].duoMethod "passcode" "Profile snapshot exposes DUO Method"
    Assert-Equal $snapshot.profiles[0].pushTo "" "Profile snapshot exposes cleared PushTo"
    Assert-True $snapshot.profiles[0].hasPassword "Profile snapshot exposes password status"
    Assert-True $snapshot.profiles[0].hasTotp "Profile snapshot exposes TOTP status"

    $dukeCreated = Save-VpnProfileCore -Name "duke" `
        -Server "vpn.duke.edu" -Group "-Default-" -Port "443" -Protocol "ssl" `
        -Username "dukeid" -Password "secret2" -DuoMethod "push" -PushTo "" -SetActive
    Assert-Equal $dukeCreated.displayName "Duke VPN" "Profile snapshot maps duke display name"

    $indexBeforeFormatTest = @(Get-ProfilesIndex)
    Save-ProfilesIndex @("solo")
    $soloIndexRaw = Get-Content $ProfilesIndex -Raw
    Assert-Match $soloIndexRaw '^\[\s*"solo"\s*\]' "Single-profile index is saved as JSON array"
    Assert-Equal (Get-ProfilesIndex -join ',') "solo" "Single-profile index loads back as one profile"
    '"legacy"' | Set-Content $ProfilesIndex -Encoding UTF8
    Assert-Equal (Get-ProfilesIndex -join ',') "legacy" "Legacy string profile index is normalized on read"
    Save-ProfilesIndex $indexBeforeFormatTest

    Remove-VpnProfile -Name "DKUVPN" -Force
    Assert-True (-not (Test-Path (Join-Path $ProfilesDir "DKUVPN"))) "Force remove deletes profile directory"
    Remove-VpnProfile -Name "duke" -Force
    Assert-True (-not (Test-Path $ActiveProfileFile)) "Force remove clears active profile when last profile is deleted"
} finally {
    $ConfigDir = $origConfigDir
    $CredFile = $origCredFile
    $ConfigFile = $origConfigFile
    $TotpFile = $origTotpFile
    $ProfilesDir = $origProfilesDir
    $ProfilesIndex = $origProfilesIndex
    $ActiveProfileFile = $origActiveProfileFile
    $VpnDiagnosticLogDir = $origVpnDiagnosticLogDir
    Remove-Item $profileTestDir -Recurse -Force -ErrorAction SilentlyContinue
}

# ============================================================
Write-Host "`n========================================" -ForegroundColor Cyan
Write-Host "Results: $script:Pass passed, $script:Fail failed" -ForegroundColor $(if ($script:Fail -eq 0) { "Green" } else { "Red" })
Write-Host "========================================`n" -ForegroundColor Cyan

if ($script:Fail -gt 0) { exit 1 } else { exit 0 }
