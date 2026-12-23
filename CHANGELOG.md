# 版本记录

## 2.0.0-beta.2 · 尚未发布下载包

- 在诊断中分别展示系统代理、实际抽查的 IPv4 路由、普通 DNS 对照和 Wi-Fi 专用通道的解析结果。仅有虚拟网卡或收到疑似 Fake-IP 都不会被当作认证失败。
- 在终端运行 `wifi-fix --diagnose` 或 `--verbose` 查看摘要。普通检查只写入本机日志，保持事件协议 v1 和联网验证条件不变。
- 新增 [Clash 与 Surge 的酒店认证指南](docs/proxy-guide.md)和 [Agent 排障步骤](docs/agent-api.md#代理环境下的-agent-排障)。

## [2.0.0-beta.1](https://github.com/wangjialiang678/wifi-fix/releases/tag/v2.0.0-beta.1) · 预发布

- 新增单文件命令 `wifi-fix`，无需安装应用、Python 或 Chrome，可通过 `--print-script` 检查内嵌脚本。
- 原生 Swift 通道和系统 WebKit 认证窗口，应用包无需 Python 或第三方浏览器。保留源码脚本的原有后端。
- 新增 macOS 菜单栏应用、可收起的实时进度窗口、仅诊断、本次日志与脱敏摘要，支持兼容的 MacSleep 宿主。
- 命令行支持逐行 JSON 状态，跨入口互斥，分开报告页面加载、联网验证、配置写回和代理核验。
- 修复手动写回失败时的退出码。按数据读取旧版网络快照，隐藏认证链接中的路径、查询与片段。
- 默认检查仍不改变网络配置。高级修复保留在命令行。

## 1.3.1

- 完善浏览器主文档确认及专用 Wi-Fi 通道诊断。
