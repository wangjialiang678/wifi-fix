# 酒店 Wi-Fi 认证页：直接操作指南

## 给使用者

连接酒店 Wi-Fi 后运行：

```bash
wifi-fix
```

脚本会先等待 Wi-Fi 完成地址分配，再寻找真实认证地址。快速路径成功时不修改网络；如果仍未确认联网，或认证地址可能被系统代理、固定 DNS妨碍，脚本会请求管理员授权，备份设置后自动修复一次，最后只打开一个页面。完成登录后，脚本确认网络已经放行，再自动恢复运行前的代理和 DNS。

如果没有找到认证页面：

```bash
wifi-fix --repair
```

该命令会备份当前设置，恢复自动 DNS，关闭系统代理并更新 DHCP，然后重新识别认证地址。认证完成后如需恢复原设置：

```bash
wifi-fix --restore
```

正常使用时不再需要手动执行恢复命令。它只用于等待被中断、自动恢复被关闭或需要手工回退的情况。

默认界面只显示必要进度，详细信息保留在日志。需要现场查看完整诊断时使用 `wifi-fix --verbose`。

仍然失败时收集诊断：

```bash
wifi-fix --diagnose
```

把这个文件交给 AI：

```text
~/Library/Logs/wifi-fix/latest.log
```

不要公开上传同目录的 `.evidence` 文件夹，其中可能有酒店的一次性认证参数。

每次连接新的酒店 Wi-Fi 都应重新运行。电脑重启后，如果酒店没有自动放行当前设备，也需要重新运行。

## 给诊断问题的 AI

先读 `latest.log`，按以下顺序判断，不要先猜代理或 DNS：

1. `NETWORK` 是否有 IP、网关和正确的默认接口。
2. `NETWORK_READY` 是否拿到地址；未就绪时不要立刻开始网页诊断。
3. `NETWORK_STABILITY` 是否为 `stable=true`。如果网络中途切换，该次日志不能代表原来的酒店 Wi-Fi。
4. `RESULT`：`portal-opened` 表示已找到并打开；`internet-already-open` 表示无需认证；`captive-assistant-launched` 表示系统认证窗口已拉起；`portal-not-found` 才进入故障分析。
5. `PROBE`：区分 `dns`、`connect`、`transfer-timeout` 和已有 HTTP 响应。
6. `CAPTIVE_AGENT`：`local-proxy-interface-conflict` 表示 macOS 认证组件被本机系统代理与 Wi-Fi 接口绑定冲突卡住，应关闭系统代理并重启认证流程。
7. `DETECTION`：检查 `http-302`、`http-refresh`、`javascript`、`meta-refresh` 或 `wisp-nexturl`。
8. `DHCP` 与 `DNS`：如果 DHCP 给出的 DNS 与 configured/effective DNS 不同，固定 DNS 可能需要恢复为自动。
9. `GATEWAY`、`TCP_TEST` 和 `HTTPS_TEST`：确定故障在本地链路、普通 HTTP、HTTPS 还是酒店上游。

结论必须引用对应日志字段，并区分事实与推测。网关 80/443 关闭、存在隧道接口或使用固定 DNS，都不能单独证明它们是根因。

## 给实现同类工具的人

- 使用普通 HTTP 探测，因为认证网关通常不能用正常证书拦截 HTTPS。
- 同时包含域名和 IP 探测地址。
- 请求探测必须显式绕过系统代理。
- 解析 HTTP `Location`、HTTP `Refresh`、完整或动态拼接的 JavaScript location、Meta Refresh 和 WISPr `NextURL`。
- 识别到第一个可信认证地址后停止，只打开一次。
- 默认先走无修改的快速路径；仍未确认联网时自动修复一次。已找到认证地址但系统代理或固定 DNS仍开启时，也先修复再打开。修复前备份 DNS 和所有系统代理状态，并提供恢复命令。
- DHCP 未就绪时等待，不要用一份空 IP 日志误判。
- 关闭系统代理后重启 `captiveagent`，再拉起 macOS 自带认证窗口；仅关闭开关不会自动重试已经失败的认证流程。
- 每次记录运行前后的网络指纹，防止分析错网络。
- 摘要日志脱敏；原始响应限制为当前用户可读。
- 不要把“访问默认网关”当成唯一办法，也不要只看 HTTP 状态码。

## 可用于经验贴的简明解释

酒店 Wi-Fi 认证页不弹出时，电脑通常已经连上局域网，只是没有拿到真正的登录地址。认证网关会拦截普通 HTTP 请求，并通过 302、网页脚本或 WISPr 等方式返回登录入口。另一类常见问题是 macOS 的认证组件继承了本地系统代理，却又被限定只能走 Wi-Fi，导致它无法访问本机代理。`wifi-fix` 会识别这两类情况，提取准确入口，或备份设置后重启系统认证流程，并只打开一个页面。
