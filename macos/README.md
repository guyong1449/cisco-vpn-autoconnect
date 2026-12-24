# Cisco Auto Connect for macOS

Native menu-bar companion to Cisco Secure Client. It keeps the Windows implementation and configuration completely separate. Requires macOS 13+ and Cisco Secure Client (VPN module), installed through your institution.

## Install

Install Apple's Command Line Tools if Swift is not present: `xcode-select --install`. A full Xcode installation is not required for the production build. Then from the repository:

```sh
bash macos/build-app.sh --install
```

The script builds for the Mac's native architecture, validates the app signature and installs **Cisco Auto Connect.app** into `~/Applications`. It opens the app. Its lock/shield icon appears at the right of the macOS menu bar (not in the Dock). To launch it later, open Applications in your home folder or Spotlight-search Cisco Auto Connect. To build without installing, run `bash macos/build-app.sh`; the output is in `macos/dist`. The build is ad-hoc signed for local use, not distributed as a notarized Cisco client. An existing CSO Connect or Cisco Auto Connect bundle with the same application identifier is retained as a hidden backup during replacement. The login Keychain identity and preferences are preserved; quit the menu-bar companion before updating (the VPN tunnel may remain connected).

## Connect

1. Click the menu-bar shield. Choose **DKU** or **Duke** and click **Edit profile**.
2. Enter your own NetID, exact group name, and password. Save. The password goes to the macOS login Keychain, not a config file. It never goes into a shell command or log.
3. Leave **Push device** blank if Cisco shows exactly one Push option. For multiple devices, enter the specific number shown by Cisco. If the option changes, update the saved number; unrecognized or ambiguous prompts fail without blindly sending a push.
4. Click **Connect · Duo Push** and approve the request in Duo Mobile. When complete, the app rechecks Cisco's state and indicates whether the VPN really is connected.
5. Click **Disconnect** to end the tunnel. Closing the popover or quitting the companion does not disconnect a session. If an operation is running, cancel or wait before quitting.

Preset defaults: DKU `portal.dukekunshan.edu.cn` / `-Default-`; Duke `vpn.duke.edu` / `INTL-DUKE`. Add custom profiles or use the institution's exact group labels; the group number is chosen from the current Cisco menu.

An institution can require a policy banner, Keychain consent, a client update, or a browser-based sign-in. A policy banner is shown for your explicit review; untrusted certificates, unsupported authentication, and repeated login prompts stop the attempt. Use **Open Cisco Client** if the CLI cannot complete the flow. There are no automatic retries or background Duo requests. This macOS version does not import Windows DPAPI data, TOTP seeds, or QR secrets.

Non-secret profile settings are stored in macOS preferences. Removing a profile removes its corresponding Keychain entry; changing its host or username requires a password for the new identity. Keychain entitlements may prompt again after locally rebuilding an ad-hoc signed app; review the macOS prompt as usual.

## Tests and architecture

`swift test` requires an Xcode toolchain that includes XCTest. Some Command Line Tools-only installations can build the application but omit XCTest; use the native macOS GitHub Actions workflow for the full test suite in that case.

```sh
swift test --package-path macos
bash macos/build-app.sh
```

- `CSOConnectCore`: Cisco CLI path detection, prompt state machine, process pipes, actual VPN state check; mock-client tests never contact a VPN server.
- `CSOConnect`: native macOS menu-bar panel, profile editor, saved-password Keychain integration, manual Duo approval, optional policy banner acknowledgement.
- Workflow `macOS build and tests`: compiles, runs tests and packages an app artifact. It is not a live authentication test; real-world Cisco prompt variants must be verified on the user's Mac.

## 中文快速说明

这是同一仓库的 Mac 原生菜单栏应用，Windows 版本不受影响。

- 安装：运行 `bash macos/build-app.sh --install`（仅需 Command Line Tools；运行完整单元测试则需要含 XCTest 的 Xcode 工具链）；应用位于 `~/Applications/Cisco Auto Connect.app`，右上角菜单栏显示锁盾图标。
- 首次使用：选择 DKU 或 Duke，编辑对应 VPN 分组、NetID、密码后保存。密码只存入 macOS 登录钥匙串。若只有一个 Duo Push 设备，不必填设备序号；多个设备时按 Cisco 实际菜单填写。
- 日常使用：点 Connect · Duo Push，然后在手机 Duo 中批准。软件从 Cisco 状态确认连接；断开需点击 Disconnect，而非退出本工具。
- 安全检查：服务器证书异常不会自动接受；机构要求展示的使用条款需本人确认，浏览器登录等不支持的认证会提示转入 Cisco 官方客户端。不自动重试 Duo，也不复制 Windows 配置或保存 TOTP 密钥。

参考：[Cisco CLI 文档](https://www.cisco.com/c/en/us/td/docs/security/vpn_client/anyconnect/Cisco-Secure-Client-5/admin/guide/b-cisco-secure-client-admin-guide-5-0/customize-localize-anyconnect.html) · [DKU VPN 指南](https://it.dukekunshan.edu.cn/vpn-installation-and-connection/) · [Duke Duo VPN 指南](https://oit.duke.edu/help/articles/kb0028460/).
