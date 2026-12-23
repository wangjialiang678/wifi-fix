# 酒店 Wi-Fi 认证页：直接操作指南

## 给使用者

在包含 `bin/` 的项目目录内运行以下命令。无需安装到系统目录。请提前确认已有 Python 3.9+ 和一个 Chromium 系浏览器。

```bash
./bin/wifi-fix
```

保持终端运行，在独立窗口完成登录。脚本优先探测数字 IP，再探测域名和网关。遇到 DNS 假地址会尝试下一台 DHCP DNS，最后试网关。首轮未找到入口时，只对历史上成功过的核心候选做一轮有界重试，不无限循环。只有收到明确入口、HTTP 511 或可疑 Apple 页面时才尝试打开一页。缺少 Chromium 系浏览器时会尝试系统助手，其路径无法保证。不要关闭证书验证。

主页面加载仅表示浏览器收到了对应文档的 `DOMContentLoaded` 或 `load` 事件。放行另用 Wi-Fi 路径的 HTTP 和证书验证通过的 HTTPS 两个 Apple 响应判断。成功、关闭窗口、切换网络、Ctrl+C 或超时都会结束独立会话并清理临时目录。默认认证等待 180 秒，单轮检测耗时可能延长收尾。正常模式返回 2 表示未确认，请保留现有服务，稍后重试。不要为继续求助而关闭 Clash 或重置网络。

纯诊断用 `./bin/wifi-fix --diagnose`。本页后续命令以已安装版本为例，直接运行项目时请把 `wifi-fix` 换成 `./bin/wifi-fix`。

### 不断网测试与 AI 保网

先在项目目录执行 `make all` 和 `make check-darwin`，这些检查不需要切换网络。酒店现场直接运行本地 `wifi-fix` 即可，不依赖云端 AI、下载依赖或修改 Clash。

需要让 AI 在真网测试期间继续在线时，优先用手机 USB 共享网络或 USB Wi-Fi 网卡建立第二出口，让热点保持默认联网路径，酒店 Wi-Fi 由 `wifi-fix` 绑定使用。不要让单张 Wi-Fi 网卡在酒店和热点之间反复切换。没有第二出口时，先完成离线检查，再手动切到酒店运行本地命令并保存 `latest.log`，切回热点后再交给 AI。

### 仅在能接受短时断网时考虑的旧修复模式

`wifi-fix --repair` 会备份 Wi-Fi 设置，临时切换为自动 DNS 并让现有 Wi-Fi 服务重新获取租约。如果发现旧版留下的临时 DHCP 服务，它会只清理匹配此 Wi-Fi 接口的旧记录。有隔离浏览器时，认证和恢复过程都保留代理设置。没有隔离浏览器时，完整救援会暂时关闭 Wi-Fi 代理、重启 macOS 认证组件，可能短时中断连接或影响 Clash。

修复模式默认在确认网络放行、等待超时、切换网络或运行中断时尝试还原修改。自动还原被关闭或没能完成时，可以从最近的快照手动还原：

```bash
wifi-fix --restore
```

如果终端先显示设置已写回，随后提示原系统代理尚未生效，可在方便短时断网时，从本机终端手动停用并重新启用 Wi-Fi 网络服务。若服务改过名，请将命令里的 `Wi-Fi` 换成实际服务名。

```bash
sudo networksetup -setnetworkserviceenabled "Wi-Fi" off
sudo networksetup -setnetworkserviceenabled "Wi-Fi" on
```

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
4. `USER_STATUS message` 是终端实际提示。`OPEN status=launched` 仅说明进程启动；`PAGE status=loaded` 只表示主文档触发 `DOMContentLoaded` 或 `load`。失败时同一行给出 `reason`、`host` 和可用的 `http`，这些字段按 `frameId + requestId` 归属主文档，iframe 不算。
5. `PROBE` 记录响应或失败阶段。`TRANSPORT failures` 是失败的 SOCKS 会话数，`DIRECT_FAIL count` 是底层拨号尝试数，两者不要求相等。下行字节和连接数都不能单独证明页面可用。
6. `DIRECT_FAIL`、`DIRECT_OK` 和 `DNS` 是结束时的有界聚合：优先 portal 主机，其余按次数排序；最多 6 类失败、3 类成功、4 个相关 DNS 主机。`answers` 保留原始 A 记录，`usable` 是过滤后可用于直连的地址。
7. `CAPTIVE_AGENT` 中的 `local-proxy-interface-conflict` 表示 macOS 认证组件的接口限制使它无法连接本机代理。优先通过隔离浏览器完成认证。
8. `DETECTION`：检查 `http-302`、`http-refresh`、`javascript`、`meta-refresh` 或 `wisp-nexturl`。
9. `DHCP` 与 `DNS`：如果 DHCP 给出的 DNS 与 configured/effective DNS 不同，固定 DNS 可能需要恢复为自动。
10. `TCP_TEST`、`GATEWAY_TCP`、`DNS_TEST` 带 `path=unbound`，只作系统路径对照。`HTTPS_TEST path=bound-socks5` 走专用通道。两种路径可能不同。
11. 恢复阶段看 `AUTO_RESTORE`（手动恢复看 `RESULT`）及 `PROXY_VERIFY`。前者记录写回是否成功。后者读取 `scutil --proxy` 的默认代理，核对 HTTP、HTTPS、SOCKS 的开关和启用端点，以及 PAC 和自动发现。结果为 `matched`、`mismatch`、`unknown` 或 `not-wifi-primary`。认证是否得到确认由 `LOGIN` 单独记录。

结论必须引用对应日志字段，并区分事实与推测。网关 80/443 关闭、存在隧道接口或使用固定 DNS，都不能单独证明它们是根因。

## 给实现同类工具的人

- 使用普通 HTTP 探测，因为认证网关通常不能用正常证书拦截 HTTPS。
- 同时包含域名和 IP 探测地址。
- 请求探测必须显式绕过系统代理。
- 解析 HTTP `Location`、HTTP `Refresh`、完整或动态拼接的 JavaScript location、Meta Refresh 和 WISPr `NextURL`。
- 识别到第一个可信认证地址后停止，只打开一次。
- 默认只读探测。认证窗口使用私有临时配置和直接连接，显式修复前备份 DNS 和系统代理。
- DHCP 未就绪时等待，不要用一份空 IP 日志误判。
- 缺少隔离浏览器时，显式修复可暂时关闭 Wi-Fi 代理并重启 `captiveagent`，再拉起 macOS 自带认证窗口。
- 每次记录运行前后的网络指纹，防止分析错网络。
- 摘要日志脱敏；原始响应限制为当前用户可读。
- 不要把“访问默认网关”当成唯一办法，也不要只看 HTTP 状态码。

## 可用于经验贴的简明解释

酒店 Wi-Fi 认证页不弹出时，电脑通常已经连上局域网。认证网关会拦截普通 HTTP 请求，并通过 302、网页脚本或 WISPr 等方式返回登录入口。macOS 的认证组件有时无法在 Wi-Fi 接口限制下连接本机代理。`wifi-fix` 会通过 Wi-Fi 探测入口，并在绕过代理的独立窗口中打开认证页。
