# wifi-fix

`wifi-fix` 用来解决 macOS 已连接酒店、机场或咖啡店 Wi-Fi，但认证页面没有自动弹出的问题。

它会等待 Wi-Fi 完成地址分配，再绕过系统代理发送普通 HTTP 请求，识别认证网关返回的真实登录地址，然后只打开一个有用的页面。如果系统日志明确表明 macOS 认证组件被本地系统代理卡住，默认模式会先备份设置，再自动修复并重启认证流程；其他失败不会自动修改设置。

## 安装

```bash
cd wifi-fix
./install.sh
```

先从当前项目页面下载或克隆仓库，再进入仓库目录执行上述命令。文档不写死托管账号或个人目录。

默认安装到 `~/.local/bin/wifi-fix`。如果终端找不到命令，按安装器提示把 `~/.local/bin` 加入 `PATH`。

## 使用

连接酒店 Wi-Fi 后运行：

```bash
wifi-fix
```

正常情况不需要管理员权限。只有确认发生系统认证组件与本地代理冲突时，脚本才会请求管理员授权进行可恢复修复。

如果仍未找到认证页面，运行完整修复：

```bash
wifi-fix --repair
```

`--repair` 会先备份当前 DNS 和系统代理设置，再恢复自动 DNS、暂时关闭系统代理并更新 DHCP。需要恢复原设置时运行：

```bash
wifi-fix --restore
```

只收集信息、不打开浏览器：

```bash
wifi-fix --diagnose
```

完全禁止默认模式自动修改设置：

```bash
wifi-fix --no-auto-repair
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
zsh tests/test.sh
```

项目仅支持 macOS，主脚本使用系统自带工具，无第三方运行时依赖。
