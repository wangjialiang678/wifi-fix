# wifi-fix

`wifi-fix` 用来解决 macOS 已连接酒店、机场或咖啡店 Wi-Fi，但认证页面没有自动弹出的问题。

默认模式等待 DHCP 就绪，在本机临时启动一个只监听回环地址的 SOCKS5 转发器。入口探测和独立认证窗口共用它，由转发器在 Wi-Fi 上解析域名和建连。Clash、系统代理、DNS、路由和已有浏览器配置保持原样。

## 直接运行与安装

离线运行需要本机已有 Python 3.9 或更高版本和 Chrome、Chromium、Brave 或 Edge。Python 只使用标准库。可预先在项目目录运行 `./bin/wifi-fix --version` 和 `python3 --version` 核对环境。外出时保留 `bin` 里的两个文件，连接酒店 Wi-Fi 后直接运行 `./bin/wifi-fix`。

如需安装到个人命令目录，运行以下脚本。

```bash
cd wifi-fix
./install.sh
```

先从当前项目页面下载或克隆仓库，再进入仓库目录执行上述命令。文档不写死托管账号或个人目录。

默认将 `wifi-fix` 和 `wifi_transport.py` 一起安装到 `~/.local/bin/`。如果终端找不到命令，按安装器提示把 `~/.local/bin` 加入 `PATH`。

## 使用

连接酒店 Wi-Fi 后运行：

```bash
wifi-fix
```

默认模式无需管理员权限。请保持终端运行，在独立窗口完成认证。主页面加载和 Wi-Fi 放行分开确认。默认等待 180 秒，检测到网络变化、关闭窗口或按 Ctrl+C 会结束临时会话。正常模式退出码 0 表示通过联网检查，2 表示未确认。缺少隔离浏览器时，系统认证助手只能作为备用，无法保证它使用专用通道。

要保留 AI 和其他应用的连接，请优先使用默认模式或 `--diagnose`。仅在明确接受网络设置变化和短时断网时，才考虑需要管理员权限的修复。

```bash
wifi-fix --repair
```

`--repair` 会先备份 Wi-Fi 设置，再临时切换为自动 DNS 并更新现有 Wi-Fi 服务的 DHCP 租约。有隔离浏览器时，修复和还原都保留代理设置。缺少隔离浏览器时，完整救援会暂时关闭 Wi-Fi 代理并重启 macOS 认证组件，可能短时影响连接和 Clash。

修复模式最多等待 3 分钟，然后自动还原本次修改的配置。超时、切换网络或中断时也会尝试还原。需要从最近快照手动还原时运行：

```bash
wifi-fix --restore
```

只收集信息、不打开浏览器：

```bash
wifi-fix --diagnose
```

修复后如果需要保留当前设置：

```bash
wifi-fix --repair --no-auto-restore
```

自动或手动恢复时，终端会分别报告设置写回和 macOS 默认代理的核验结果。代理仍未生效时可参照[直接操作指南](docs/direct-guide.md)。

默认终端只显示“检查、打开认证、等待、恢复”等必要状态，详细诊断全部写入日志。排错时可显示完整过程：

```bash
wifi-fix --verbose
```

## 日志

可直接分享给 AI 分析的摘要日志：

```text
~/Library/Logs/wifi-fix/latest.log
```

每次运行的原始响应保存在同目录的 `.evidence` 文件夹中。它可能包含酒店生成的一次性认证参数，默认权限仅限当前用户；不要把该文件夹公开上传。

摘要日志包含：当前接口、匿名网络指纹、IP、网关、DHCP、DNS、系统代理、环境代理、隧道接口、macOS 认证组件故障分类、每个探测请求的阶段和耗时、认证地址识别方式、网络是否在运行中发生切换，以及最终结论。URL 查询参数会自动脱敏。

## 识别能力

- HTTP `Location` 跳转
- HTTP `Refresh` 跳转
- 页面 JavaScript 跳转
- 动态拼接的 JavaScript 跳转
- HTML Meta Refresh
- WISPr/WISP `NextURL`
- Apple 正常联网响应，用于避免误报

## 安全边界

脚本不会绕过酒店认证、付费或使用条款，只负责找到酒店原本应展示的认证页面。公共网络实现差异很大，因此不能保证覆盖所有酒店；未识别时，日志会保留足够证据继续分析。

## 文档

- [完整复盘：教训、尝试与最终方案](docs/lessons-learned.md)
- [直接结论：用户与 AI 操作指南](docs/direct-guide.md)

## 开发

```bash
make all
make check-darwin
```

项目面向 macOS。`make all` 检查脚本语法并执行全部离线测试；用例使用环回服务与临时测试证书，需本机已有 `openssl`。`make check-darwin` 只验证真实网卡绑定和子进程清理，不发送上游 DNS 或业务请求。
