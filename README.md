# Cisco VPN AutoConnect

**macOS:** [Cisco Auto Connect — native menu-bar edition](macos/README.md). The instructions below describe the existing Windows edition.

**Mac 版：** [Cisco Auto Connect 原生菜单栏应用](macos/README.md)。下文为原 Windows 版本说明。

> **[English](#english)** | **[中文](#中文)**

---

<a id="english"></a>

## English

Cisco Secure Client auto-connect tool with DUO 2FA, multi-profile management, a GUI, and a command line.
User configuration is encrypted with Windows DPAPI.

> **Windows edition only.**
> Run commands in **PowerShell** or **CMD**.
> The GUI is supported by Python while
> connect, disconnect, and config still go through the PowerShell core script.
> All launchers use PowerShell 7 at `C:\Program Files\PowerShell\7\pwsh.exe` to avoid Cisco `vpncli` instability under Windows PowerShell 5.1.
> Before connecting, if Cisco GUI (`csc_ui`) or another `vpncli` holds the connection lock, the script automatically ends those processes.

## Features

| Feature | Description |
|---|---|
| One-click connect | `vpn-connect` completes login (~20s + DUO approval) |
| GUI | `vpn-gui` or double-click `vpn-gui.bat` |
| DUO 2FA | Push or TOTP (passcode) |
| Multi-phone DUO Push | Save a preferred DUO menu number for accounts with multiple DUO phones |
| Multi-profile | `vpn-config add/use/rm/list` manage multiple VPNs |
| TOTP full-auto | `vpn-config totp` + `vpn-connect passcode`, MFA without manual input |
| QR secret extract | `qrgui` / `qrdecode` extract TOTP secret from images for TOTP setup (`otpauth://` QR only) |
| Secure storage | Windows DPAPI encrypted credentials |
| Public IP check | GUI icon `[ ip.me ]` opens the browser to verify your current public IP |

---

## Installation

### Prerequisites

- Windows 10/11
- [Cisco Secure Client](https://www.cisco.com/) installed (with `vpncli.exe`)
- PowerShell 7 installed at `C:\Program Files\PowerShell\7\pwsh.exe`
- Python 3.10+ (QR tools and GUI only)

### Setup

```powershell
# 1. Clone repository
git clone https://github.com/guyong1449/cisco-vpn-autoconnect.git
cd cisco-vpn-autoconnect

# 2. Add cmd/ to PATH (global access)
[Environment]::SetEnvironmentVariable(
    "PATH",
    $env:PATH + ";$(Get-Location)\cmd",
    "User"
)

# 3. Restart the terminal for PATH, or double-click vpn-gui.bat (no PATH needed)
```

---

## DUO login methods

| Method | Command | Description |
|---|---|---|
| **Push** (recommended) | `vpn-connect` | Push to phone, tap Approve |
| **Passcode** (full auto) | `vpn-connect passcode` | Auto-generate 6-digit TOTP from saved secret |

If your DUO account has multiple phone numbers, you can save a preferred push target with `vpn-config set push-target 1` or `2`.
This field is optional. Default is `1` when multiple push devices are shown. If only one phone is enrolled, leave it blank and the script will auto-select the only push option.

---

## Duke Kunshan VPN setup

### GUI setup

```powershell
vpn-gui              # or double-click vpn-gui.bat
```

![VPN Auto-Connect GUI — connected DKU profile with status, DUO method, and log](tools/gui.png)

1. Click `[+]` to add a profile, choose **DKU VPN** preset
2. Enter NetID and Password, then choose the appropriate DKU group
3. Choose **DUO Method** for this profile, then save
4. Optional: fill **PushTo** with your preferred Cisco DUO menu number only if your account has multiple DUO phones; default is `1`, and a single-phone account can leave it blank
5. Click **Connect**. For DKU / Duke presets, the tool sends `connect <server>`, then Cisco plus the VPN server negotiate the lower-level protocol, and the saved group name is resolved from the live Cisco menu
6. Use **Configs** to view `NetID`, password status, `Server`, `Group`, `DUO Method`, `PushTo`, and TOTP status
   GUI also includes a **Duke VPN** preset with the same simplified form, using fixed server `vpn.duke.edu`; detailed Duke setup is explained later in this README.

DKU preset groups:

- `-Default-`
- `Library Resources Only`

### CLI setup

```powershell
vpn-config add
```

Enter when prompted (example values):

```
Profile name: dku
Server:       portal.dukekunshan.edu.cn
Group:        -Default-           (press Enter)
Port:         443                 (press Enter)
Protocol:     ssl                 (press Enter)
Push target:  (optional; press Enter to skip)
DUO method:   push                (press Enter)
Username:     your-netid
Password:     ********
```

You can also set push target later: `vpn-config set push-target 1`

### Duke VPN setup

```powershell
vpn-gui
```

1. Click `[+]`, choose **Duke VPN**
2. Enter NetID and Password
3. Choose the appropriate Duke group. Start with `INTL-DUKE` (default)
4. Choose **DUO Method**, save, then connect
5. Duke preset connections send only `connect vpn.duke.edu`; Cisco and the Duke VPN service negotiate the lower-level protocol, and the script maps your saved group name to the live Cisco menu number at connect time
6. On the first Duke connect, Cisco may spend extra time on update checks or component downloads before the tunnel IP appears; the GUI extends Stage 2 IP polling to **90s** in that case (default **3s** otherwise)

Duke preset groups:

- `INTL-DUKE` (default)
- `-Default-`
- `Fuqua School of Business`
- `Library Resources Only`
- `Nicholas Internal`
- `PRDN`
- `Protected_Data`
- `Public Safety`
- `prod-test-1`

---

## Command reference

| Mode | Best for | Entry |
|------|----------|-------|
| GUI | Daily connect, password changes, status | `vpn-gui` |
| CLI | Scripts, remote use, batch config | `vpn-config` / `vpn-connect` |

### Basic commands

```powershell
vpn              # List all commands
vpn-connect      # Connect active profile (DUO Push)
vpn-connect -Preset dku
vpn-connect -Preset duke -DuoMethod push
vpn-disconnect   # Disconnect VPN
vpn-status       # Show connection status
```

### Configuration (`vpn-config`)

```powershell
vpn-config                   # Show all settings and status
vpn-config list              # Compact profile list
vpn-config add               # Add new profile
vpn-config use dku           # Switch to dku profile
vpn-config set <key> <value> # Quick setting change
vpn-config totp              # Save TOTP secret
vpn-config rm <name>         # Remove a profile
vpn-config reset-all         # Full reset and re-setup
```

### Quick settings examples

```powershell
vpn-config set server portal.dukekunshan.edu.cn   # Server
vpn-config set group "-Default-"                   # Group
vpn-config set port 8443                           # Port
vpn-config set protocol ipsec                      # Protocol
vpn-config set user newuser                        # Username and password (prompted)
vpn-config set duo passcode                        # Default DUO method
vpn-config set push-target 1                       # Optional preferred DUO menu number
```

### Multi-profile example

```powershell

# Add another VPN
vpn-config add
# Name:     company
# Server:   vpn.company.com
# Group:    Corporate-VPN
# Port:     8443
# Protocol: ipsec
# Username: jsmith
# Password: ********

# List profiles
vpn-config list
#   * dku       portal.dukekunshan.edu.cn:443
#     company   vpn.company.com:8443

# Switch profile
vpn-config use company

# Connect
vpn-connect
```

**Process notes:**

- Before connect, if **Cisco GUI** (`csc_ui`), `vpnui`, or another **vpncli** blocks the session, the script ends those processes
- After connect, run `vpn-disconnect` to disconnect, the Cisco system-tray GUI restarts when done
- If DUO Push shows multiple `Push to ...` options, set `vpn-config set push-target N` or GUI **PushTo**; otherwise the script sends menu `1`

---

## TOTP full-auto login

TOTP is a 6-digit code that rotates every 30 seconds, same as Google Authenticator (RFC 6238). `vpn-config totp` saves the Base32 secret locally, DPAPI encrypted.

Push needs action on your phone. `vpn-connect passcode` uses the saved secret to fill MFA automatically via `vpncli`.

> DKU VPN DUO QR codes are usually `duo://` activation links, not TOTP secrets. For DKU, use **DUO Push**.

If the QR is standard `otpauth://totp/...`, or you already have a Base32 secret, follow these three steps.

**Step 1: Extract secret**

```powershell
# QR tool dependencies (shared by qrgui / qrdecode)
pip install pyzbar Pillow

# From repo root, add tools/ to PATH (once, like cmd/, then restart terminal)
[Environment]::SetEnvironmentVariable(
    "PATH",
    $env:PATH + ";$(Get-Location)\tools",
    "User"
)

# Option A — GUI (recommended): Ctrl+V paste, drag image, or pick a file
qrgui
# GUI prints English label Secret:, copy the Base32 after it (A–Z, 2–7 only)

# Option B — CLI: when you have the image path
qrdecode screenshot.png

```

**Step 2: Save secret**

```powershell
vpn-config totp
# Paste Base32 secret (A-Z, 2-7 only, not a duo:// link)
# Run vpn-config to confirm TOTP is saved
```

**Step 3: Full-auto connect**

```powershell
vpn-connect passcode
```

---

## Security

- **Credential encryption**: Windows DPAPI (`CurrentUser` scope), only the current Windows user can decrypt
- **Config directory permissions**: Restricted to the current user
- **Do not commit credentials**: `.gitignore` excludes the config directory

---

## File structure

```
cisco-vpn-autoconnect/
├── vpn-auto-connect.ps1      # Core script (PowerShell)
├── vpn-gui.bat               # GUI launcher (calls vpn-gui.vbs)
├── vpn-gui.vbs               # Silent GUI launcher
├── README.md                 # This file
├── LICENSE                   # MIT License
├── .gitignore
│
├── assets/
│   └── vpn-auto-connect.ico  # GUI / taskbar icon
│
├── cmd/                      # Command entry points
│   ├── vpn.cmd               # List commands
│   ├── vpn-connect.cmd       # Connect
│   ├── vpn-disconnect.cmd    # Disconnect
│   ├── vpn-status.cmd        # Status
│   ├── vpn-config.cmd        # Config manager
│   └── vpn-gui.cmd           # Launch GUI
│
└── tools/                    # Auxiliary tools
    ├── qrdecode.py           # QR decoder (CLI)
    ├── qrdecode_gui.py       # QR decoder (GUI)
    ├── qrdecode.bat          # CLI launcher
    ├── qrgui.bat             # GUI launcher (calls qrgui.vbs)
    ├── qrgui.vbs             # Silent QR GUI launcher
    ├── vpn-gui.py            # VPN GUI manager
    └── gui.png               # GUI screenshot (README)
```

---

## License

[MIT](LICENSE)

---

<a id="中文"></a>

Cisco Secure Client 自动连接工具，支持 DUO 2FA、多配置管理、GUI 和命令行。
用户配置通过 Windows DPAPI 加密存储。

> 以下安装与命令仅适用于 **Windows**，
> 命令行请在 **PowerShell** 或 **CMD** 里执行。
> GUI 是 Python 图形界面，
> 连接、断开和配置仍由 PowerShell 核心脚本完成。
> 所有启动入口固定使用 `C:\Program Files\PowerShell\7\pwsh.exe`，避免 Cisco `vpncli` 在 Windows PowerShell 5.1 下不稳定退出。
> 连接前若 Cisco GUI（`csc_ui`）或其它 `vpncli` 占用了连接功能，脚本会结束这些进程。

## 功能特性

| 功能 | 说明 |
|---|---|
| 一键连接 | `vpn-connect` 自动完成登录（约 20s + DUO 审批） |
| GUI 界面 | `vpn-gui` 或双击 `vpn-gui.bat` |
| DUO 双因素 | Push / TOTP（passcode）两种方式 |
| 多手机号 DUO Push | 多个 DUO 手机号时，可保存首选 DUO 菜单序号 |
| 多配置管理 | `vpn-config add/use/rm/list` 管理多个 VPN 配置 |
| TOTP 全自动 | `vpn-config totp` + `vpn-connect passcode`，MFA 无需手动操作 |
| QR 提取密钥 | `qrgui` / `qrdecode` 从图片提取 TOTP 密钥，供 TOTP 配置使用（需 `otpauth://` 格式） |
| 安全存储 | Windows DPAPI 加密凭据 |
| 公网 IP 检查 | 点击 GUI按钮 `[ ip.me ]` 跳转浏览器, 验证当前公网 IP |

---

## 安装

### 前置条件

- Windows 10/11
- [Cisco Secure Client](https://www.cisco.com/) 已安装（含 `vpncli.exe`）
- PowerShell 7，安装路径为 `C:\Program Files\PowerShell\7\pwsh.exe`
- Python 3.10+（仅 QR 工具和 GUI 需要）

### 安装步骤

```powershell
# 1. 克隆仓库
git clone https://github.com/guyong1449/cisco-vpn-autoconnect.git
cd cisco-vpn-autoconnect

# 2. 添加 cmd/ 到 PATH（全局可用）
[Environment]::SetEnvironmentVariable(
    "PATH",
    $env:PATH + ";$(Get-Location)\cmd",
    "User"
)

# 3. 重启终端使 PATH 生效，也可直接双击 vpn-gui.bat 启动 GUI（无需 PATH）
```

---

## DUO 登录方式

| 方式 | 命令 | 说明 |
|---|---|---|
| **Push**（推荐） | `vpn-connect` | 推送通知到手机，点「Approve」通过 |
| **Passcode**（全自动） | `vpn-connect passcode` | 用本地 TOTP 密钥自动生成 6 位验证码 |

如果你的 DUO 账号绑定了多个手机号，可以用 `vpn-config set push-target 1` 或 `2` 保存首选 DUO 菜单序号。
这个字段是可选的。多个设备时默认按 `1` 处理；如果账号里只有一个已认证手机，可以留空跳过，脚本会自动选择唯一的 Push 选项。

---

## DKU VPN 配置指南

### GUI 配置

```powershell
vpn-gui              # 或双击 vpn-gui.bat
```

![VPN Auto-Connect GUI — 已连接 DKU 配置，含状态、DUO 方式与日志](tools/gui.png)

1. 点 `[+]` 添加配置，选 **DKU VPN** 预设
2. 填写 NetID 和 Password，然后选择对应的 DKU 组
3. 先为当前配置选择 **DUO Method**，再保存
4. 如有多个 DUO 手机号，可选填 **PushTo** 为想使用的 Cisco DUO 菜单序号；默认是 `1`，若只有一个手机可留空
5. 保存后点 **Connect**。对于 DKU / Duke 预设，工具只发送 `connect <server>`，底层协议交给 Cisco 客户端和 VPN 服务端协商，已保存的组名会在连接时动态映射到 Cisco 当前菜单序号
6. 用 **Configs** 查看 `NetID`、密码状态、`Server`、`Group`、`DUO Method`、`PushTo` 和 TOTP 状态
   GUI 也提供 **Duke VPN** 预设，表单和 DKU 一样简化，服务器固定为 `vpn.duke.edu`；后文会详细说明 Duke 的配置流程。

DKU 预设可选组：

- `-Default-`
- `Library Resources Only`

### 命令行配置

```powershell
vpn-config add
```

按提示输入（示例值）：

```
Profile name: dku
Server:       portal.dukekunshan.edu.cn
Group:        -Default-           (直接回车)
Port:         443                 (直接回车)
Protocol:     ssl                 (直接回车)
Push target:  (可选，直接回车跳过)
DUO method:   push                (直接回车)
Username:     your-netid
Password:     ********
```

也可事后设置 Push 目标：`vpn-config set push-target 1`

### Duke VPN 配置

```powershell
vpn-gui
```

1. 点 `[+]`，选择 **Duke VPN**
2. 输入 NetID 和 Password
3. 选择对应的 Duke 组，优先使用 `INTL-DUKE`（默认）
4. 选择 **DUO Method**，保存后再连接
5. Duke 预设连接时只发送 `connect vpn.duke.edu`；底层协议由 Cisco 和 Duke VPN 服务端协商，脚本会在连接时把你保存的组名映射成 Cisco 当前菜单里的正确序号
6. 第一次连 Duke 时，Cisco 可能会先做更新检查或下载组件，隧道 IP 出现会更慢；此时 GUI 会把 Stage 2 IP 轮询延长到 **90s**（平时默认 **3s**）

Duke 预设可选组：

- `INTL-DUKE`（默认）
- `-Default-`
- `Fuqua School of Business`
- `Library Resources Only`
- `Nicholas Internal`
- `PRDN`
- `Protected_Data`
- `Public Safety`
- `prod-test-1`

---

## 配置与命令速查

| 方式 | 适合 | 入口 |
|------|------|------|
| GUI | 日常连接、改密码、看状态 | `vpn-gui` |
| 命令行 | 脚本、远程、批量改配置 | `vpn-config` / `vpn-connect` |

### 基础命令

```powershell
vpn              # 显示所有命令
vpn-connect      # 连接当前激活 profile（DUO Push）
vpn-connect -Preset dku
vpn-connect -Preset duke -DuoMethod push
vpn-disconnect   # 断开 VPN
vpn-status       # 显示连接状态
```

### 配置管理（统一入口 vpn-config）

```powershell
vpn-config                   # 查看所有配置和状态
vpn-config list              # 简洁列出所有 Profile
vpn-config add               # 添加新配置
vpn-config use dku           # 切换到 dku 配置
vpn-config set <key> <value> # 快速修改单项设置
vpn-config totp              # 保存 TOTP 密钥
vpn-config rm <name>         # 删除指定配置
vpn-config reset-all         # 完全重置并重新设置
```

### 快速设置示例

```powershell
vpn-config set server portal.dukekunshan.edu.cn   # 修改服务器
vpn-config set group "-Default-"                   # 修改分组
vpn-config set port 8443                           # 修改端口
vpn-config set protocol ipsec                      # 修改协议
vpn-config set user newuser                        # 修改用户名和密码（会提示输入）
vpn-config set duo passcode                        # 修改默认 DUO 方式
vpn-config set push-target 1                       # 可选：首选 DUO 菜单序号
```

### 多 VPN 配置示例

```powershell
# 添加其他 VPN
vpn-config add
# Name:     company
# Server:   vpn.company.com
# Group:    Corporate-VPN
# Port:     8443
# Protocol: ipsec
# Username: jsmith
# Password: ********

# 查看所有配置
vpn-config list
#   * dku       portal.dukekunshan.edu.cn:443
#     company   vpn.company.com:8443

# 切换到其他 VPN
vpn-config use company

# 连接
vpn-connect
```

**进程说明：**

- 连接前若 **Cisco GUI**（`csc_ui`）、`vpnui` 或其它 **vpncli** 占用连接功能，脚本会结束这些进程
- 连接结束后执行 `vpn-disconnect` 即可断开，断开后会重启 Cisco 托盘 GUI
- 如果 DUO Push 出现多个 `Push to ...` 选项，请事先 `vpn-config set push-target N` 或在 GUI 填 **PushTo**；未配置时脚本发送菜单 `1`

---

## TOTP 全自动登录

TOTP 是 6 位动态验证码，和 Google Authenticator 里那种一样（RFC 6238，每 30 秒换一组）。`vpn-config totp` 把 Base32 密钥存到本地，DPAPI 加密。

Push 需要在手机上点通过。`vpn-connect passcode` 则用本地密钥算出当前验证码，MFA 这一步可以全自动发给 `vpncli`。

> DKU VPN 的 DUO 二维码多半是 `duo://` 激活链接，提不出 TOTP 密钥，一般只能用 **DUO Push**。

二维码是标准 `otpauth://totp/...`，或者你已有 Base32 密钥，按下面三步来。

**第 1 步：提取密钥**

```powershell
# 安装 QR 工具依赖（qrgui / qrdecode 共用）
pip install pyzbar Pillow

# 在仓库根目录：把 tools/ 加入 PATH（一次即可，与 cmd/ 同理，改完后重启终端）
[Environment]::SetEnvironmentVariable(
    "PATH",
    $env:PATH + ";$(Get-Location)\tools",
    "User"
)

# 方式 A — GUI（推荐）：Ctrl+V 粘贴、拖入图片，或点击选文件
qrgui
# GUI 输出为英文标签 Secret:，复制后面的 Base32（仅 A–Z、2–7）

# 方式 B — CLI：已知图片路径时用命令行
qrdecode screenshot.png

```

**第 2 步：保存密钥**

```powershell
vpn-config totp
# 粘贴 Base32 密钥（仅 A-Z、2-7，不要粘贴 duo:// 链接）
# 运行 vpn-config 可查看 TOTP 是否已保存
```

**第 3 步：全自动连接**

```powershell
vpn-connect passcode
```

---

## 安全说明

- **凭据加密**：使用 Windows DPAPI（`CurrentUser` scope），仅当前 Windows 用户可解密
- **配置目录权限**：自动设置为仅当前用户可访问
- **不要提交凭据**：`.gitignore` 已排除配置目录

---

## 文件结构

```
cisco-vpn-autoconnect/
├── vpn-auto-connect.ps1      # 核心脚本 (PowerShell)
├── vpn-gui.bat               # GUI 启动入口（调用 vpn-gui.vbs）
├── vpn-gui.vbs               # 无窗口启动 GUI
├── README.md                 # 本文档
├── LICENSE                   # MIT License
├── .gitignore
│
├── assets/
│   └── vpn-auto-connect.ico  # GUI / 任务栏图标
│
├── cmd/                      # 命令入口
│   ├── vpn.cmd               # 显示命令列表
│   ├── vpn-connect.cmd       # 连接
│   ├── vpn-disconnect.cmd    # 断开
│   ├── vpn-status.cmd        # 状态
│   ├── vpn-config.cmd        # 配置管理
│   └── vpn-gui.cmd           # 启动 GUI
│
└── tools/                    # 辅助工具
    ├── qrdecode.py           # QR 解码 (CLI)
    ├── qrdecode_gui.py       # QR 解码 (GUI)
    ├── qrdecode.bat          # CLI 入口
    ├── qrgui.bat             # GUI 入口（调用 qrgui.vbs）
    ├── qrgui.vbs             # 无窗口启动 QR GUI
    ├── vpn-gui.py            # VPN GUI 管理器
    └── gui.png               # GUI 截图（README 用）
```

---

## License

[MIT](LICENSE)
