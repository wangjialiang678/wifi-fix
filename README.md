# Wi-Fi Fix

连上酒店、机场或咖啡店的 Wi-Fi，却没弹出登录页？Wi-Fi Fix 会查找网络提供的登录入口，最多打开一个认证窗口，并在登录后检查 Wi-Fi 是否已经联网。

[English](README.en.md) · [使用与排障](docs/direct-guide.md) · [Clash 与 Surge](docs/proxy-guide.md) · [Agent 接口](docs/agent-api.md) · [版本记录](CHANGELOG.md)

## 下载 v2.0.0-beta.1

**macOS 14 或更高版本 · Apple Silicon（M 系列芯片）**。两个版本任选一个即可，都使用系统 WebKit，无需另装 Python、Chrome 或开发工具。当前下载包不适用于 Intel Mac 或 Windows。

| 下载 | 适合谁 | 解压后 |
| --- | --- | --- |
| [菜单栏应用 GUI · ZIP](https://github.com/wangjialiang678/wifi-fix/releases/download/v2.0.0-beta.1/Wi-Fi-Fix-2.0.0-beta.1-gui-macOS-arm64.zip) | 希望点击操作、查看实时进度 | `Wi-Fi Fix.app` |
| [单文件命令行 CLI · ZIP](https://github.com/wangjialiang678/wifi-fix/releases/download/v2.0.0-beta.1/Wi-Fi-Fix-2.0.0-beta.1-cli-macOS-arm64.zip) | 使用终端、脚本或 AI Agent | `wifi-fix` |

[发布说明](https://github.com/wangjialiang678/wifi-fix/releases/tag/v2.0.0-beta.1) · [SHA-256 校验和](https://github.com/wangjialiang678/wifi-fix/releases/download/v2.0.0-beta.1/SHA256SUMS)

建议出发前下载并试开。两个测试包均为临时签名，尚未通过 Apple 公证，macOS 可能阻止首次运行。请核对来源，遇到系统警告时参阅 [Apple 安全打开应用指南](https://support.apple.com/zh-cn/102445)。如需校验，在下载目录运行 `shasum -a 256 文件名.zip`，将结果与上面的校验和比对。

## 用菜单栏应用

1. 解压 GUI 包，将 `Wi-Fi Fix.app` 拖进“应用程序”文件夹并打开。
2. 连接目标 Wi-Fi，点击菜单栏的 Wi-Fi Fix 图标，选择 **开始检查**。如果已经联网，检查会直接结束。
3. 在弹出的认证页核对网址并完成登录。浮窗会显示当前步骤、耗时和最终结果。收起浮窗后任务继续，点击菜单可以回看。
4. 遇到问题可展开 **本次运行详情** 或查看 **本次日志**。选择 **仅诊断** 会检查网络，但不会打开认证页。

如果正在运行支持集成的 MacSleep，入口会合并到它的“网络工具”菜单。选择 **打开 Wi-Fi Fix…** 查看浮窗，或选择 **Wi-Fi Fix（酒店认证）** 直接检查。退出 MacSleep 后恢复独立图标。

## 用单文件命令行

解压 CLI 包，在终端进入 `wifi-fix` 所在目录。它是独立可执行文件，无需安装 App。保持终端打开，按认证页提示操作，默认等待约 180 秒。

```sh
./wifi-fix                 # 查找入口、打开认证页并验证联网
./wifi-fix --diagnose      # 仅诊断，不打开网页
./wifi-fix --verbose       # 检查时显示详细过程
./wifi-fix --help          # 查看全部选项
```

如文件缺少执行权限，核对来源和校验和后运行 `chmod +x ./wifi-fix`。普通检查退出码 `0` 表示已确认联网，`2` 表示未确认，`1` 表示执行出错或已有任务。仅诊断退出码 `0` 表示诊断完成，联网状态需另看结果。

用于自动化时，运行 `./wifi-fix --events-json --diagnose` 获取逐行 JSON 事件。单文件版还支持 `./wifi-fix --print-script` 查看内嵌脚本。详见 [Agent 接口与二次开发](docs/agent-api.md)。

## 网络与隐私

- **开着 Clash、Surge 或 VPN，酒店 Wi-Fi 没弹窗？** 先保留现有设置，点 **开始检查**。若想改善下次的系统自动弹窗，参阅[分流示例和验证方法](docs/proxy-guide.md)。Wi-Fi Fix 不会自动修改代理客户端规则。
- 普通检查和仅诊断无需管理员权限，保留现有代理、DNS 和路由。部分 TUN、VPN 或企业网络策略可能影响认证。参阅[兼容性说明](docs/lessons-learned.md)和[验证清单](docs/verification.md)。
- Wi-Fi Fix 无法绕过登录、付费或使用条款。遇到网页证书警告请停止操作，向网络提供方核实。
- 仅在明确需要时使用命令行 `--repair`。它会修改网络配置并可能短暂断网，先阅读[修复与还原说明](docs/direct-guide.md#高级修复)。
- 反馈问题时，请先核对浮窗中的 **复制摘要**。完整日志可能含 IP、域名、DNS 和代理信息。不要上传日志、原始响应、快照或登录链接。参阅[隐私与反馈](SECURITY.md)。

## 从源码构建

在装有 Apple 命令行开发工具的 Mac 上，于仓库根目录运行以下命令。

```sh
make cli        # build/cli/wifi-fix
make app        # build/Wi-Fi Fix.app
make test-cli   # 单文件独立运行检查
make all        # 离线回归，另需 Python 3 和 OpenSSL
```

已安装 GUI 的用户也可在仓库根目录运行 `./install.sh --app`，把应用内命令链接到 `~/.local/bin`。直接运行未构建的 `./bin/wifi-fix` 或用 `./install.sh` 安装源码脚本时，兼容后端需要 Python 3.9+ 和 Chromium 系浏览器。详见[构建说明](apps/macos/README.md)。

卸载前如有未还原的网络设置，请先完成还原。单文件版只需移走可执行文件。菜单栏版请先退出，再将应用移到废纸篓。若另装了命令或软链接，请一并移走。日志与配置备份会单独保留。

[MIT License](LICENSE)
