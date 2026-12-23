# Wi-Fi Fix

连上酒店、机场或咖啡店 Wi-Fi，却没有弹出登录页？Wi-Fi Fix 会查找网络提供的认证入口，最多打开一个认证窗口，并检查 Wi-Fi 是否真的可以上网。

[English](README.en.md) · [使用与排障](docs/direct-guide.md) · [设计与兼容性](docs/lessons-learned.md) · [版本记录](CHANGELOG.md) · [验证清单](docs/verification.md)

**单文件命令和菜单栏应用均适用 macOS 14+ · 测试版**。普通检查不需要管理员权限，保留现有系统代理、DNS、路由和浏览器配置。它不能绕过登录、付费或使用条款，也无法保证所有 VPN 和认证系统都兼容。

## 出发前准备

单文件命令和应用都用系统 WebKit 打开认证页。任选其一即可，无需另装 Python、Chrome 或开发工具。遇到证书警告请停止并核对网络。

### 只用命令行

拿到与 Mac 架构匹配的单文件版后，在终端进入解压目录。文件名是 `wifi-fix`，可放在任意目录，无需安装 App。用终端直接执行，无需加 `sh` 或 `python`。

```sh
./wifi-fix --version
./wifi-fix             # 查找并打开认证页，完成登录前保留终端
./wifi-fix --diagnose  # 可选，仅诊断
```

ZIP 保留可执行权限。若直接下载的文件缺少执行权限，先核对来源与校验和，再执行 `chmod +x ./wifi-fix`。当前本地测试包使用临时签名，未获 Apple 公证，其他 Mac 可能阻止启动。

开发者可在仓库根目录运行 `make cli` 生成 `build/cli/wifi-fix`，需要 Apple 命令行开发工具。只复制这个文件即可。它内嵌同一份 zsh 脚本、快照读取器和原生网络通道。用 `./wifi-fix --print-script` 查看内嵌脚本，用 `./wifi-fix --events-json --diagnose` 接入 Agent。详见 [Agent 接口与二次开发](docs/agent-api.md)。

### 菜单栏应用

将已构建的 `Wi-Fi Fix.app` 放进 `~/Applications` 或 `/Applications` 并打开。点击 **开始检查**，在弹出的网页完成认证。收起进度窗后检查继续，点菜单可回看。只想排查时选 **仅诊断**。兼容的 MacSleep 运行时会接管菜单入口，退出后恢复独立图标。

当前源码支持本地构建，需先安装 Xcode 命令行工具。原生应用不包含 Python。详细步骤见[构建说明](apps/macos/README.md)。本地临时签名构建未获 Apple 公证。

```sh
make app
open "build/Wi-Fi Fix.app"
```

### 其他命令行方式

安装应用后，可在仓库根目录运行 `./install.sh --app` 将命令链接到应用。也可直接调用应用内命令，无需安装开发依赖。详见 [Agent 接口与二次开发](docs/agent-api.md)。

如需直接运行未构建的源码脚本，请准备 Python 3.9+ 和 Chrome、Chromium、Brave 或 Edge。缺少浏览器时会尝试系统认证助手，无法保证使用独立通道。

```sh
./bin/wifi-fix
# 可选，安装到 ~/.local/bin
./install.sh
wifi-fix --diagnose
```

默认等待认证约 180 秒。不要提前关闭认证窗口或退出终端。已联网时不会打开新网页。普通检查退出码 0 表示确认联网，2 表示未确认，1 表示执行出错或已有任务。诊断退出码 0 只表示诊断完成。

高级修复会修改系统网络配置并可能暂时断网，仅在明确需要时通过终端执行。先阅读[修复与还原说明](docs/direct-guide.md#高级修复)。

## 隐私与反馈

请在进度窗选择 **复制摘要**，核对内容后再分享。完整日志仍可能包含 IP、主机名、DNS 和代理信息。不要公开运行日志、原始响应、快照或带参数的认证地址。详见[隐私与报告问题](SECURITY.md)。

## 卸载和开发

单文件版只需移走该文件。菜单栏版退出应用后把 App 移入废纸篓。通过安装脚本安装的用户可将安装目录内的 `wifi-fix`、`wifi_transport.py`、`wifi_snapshot.zsh` 移到备份目录。移除前若有未还原的网络设置，请先完成还原。日志与备份独立保存。

`make test-cli` 构建并在临时目录验证独立命令。`make all` 运行语法检查、离线测试和界面状态回放，需要 Swift、Python 和 OpenSSL，测试只使用本地回环服务。`make check-darwin` 验证真实网卡绑定与子进程清理，不向上游发请求。另可运行 `make test-portal` 做本地 WebKit 窗口测试。

[MIT](LICENSE)
