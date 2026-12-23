# captive-browser 的 macOS 认证流程

对照 [FiloSottile/captive-browser 的 9c707dc 版本](https://github.com/FiloSottile/captive-browser/tree/9c707dc32afc6e4146e19b43a3406329c64b6f3c) 和 Wi-Fi Fix 2.0.0-beta.2。以下是源码审阅结果。没有运行第三方程序，也没有在同一酒店实测两者。

## 一次登录从哪里开始

1. [Mac 示例配置](https://github.com/FiloSottile/captive-browser/blob/9c707dc32afc6e4146e19b43a3406329c64b6f3c/captive-browser-mac-chrome.toml#L8-L23) 调用 `ipconfig getoption en0 domain_name_server`。[主程序](https://github.com/FiloSottile/captive-browser/blob/9c707dc32afc6e4146e19b43a3406329c64b6f3c/main.go#L77-L99) 取命令输出中的首个 IPv4 匹配项，没找到就退出。使用其他网卡的机器需要调整配置。
2. 本机 SOCKS5 服务监听示例指定的 `localhost:1666`。Chrome 使用独立的配置目录和隐身窗口，普通主机名的本地解析被限制。域名经 SOCKS5 交给 [自定义解析器](https://github.com/FiloSottile/captive-browser/blob/9c707dc32afc6e4146e19b43a3406329c64b6f3c/main.go#L22-L50)，它使用刚取得的 DNS，优先选 IPv4。
3. Chrome 打开 `http://example.com`，等网络送回认证内容或重定向。配置里没有酒店专用域名库。若网关不拦截这次请求，主程序没有第二轮地址探测。
4. [主进程等待浏览器命令退出](https://github.com/FiloSottile/captive-browser/blob/9c707dc32afc6e4146e19b43a3406329c64b6f3c/main.go#L105-L119)。这只能说明浏览器会话已结束，无法证明酒店已经放行。

## 开着 VPN 时，两种实现的差异

| 环节 | captive-browser 的 Mac 示例 | Wi-Fi Fix |
|---|---|---|
| DNS | 从指定网卡读取首个 DHCP DNS | 依次尝试 DHCP DNS 与网关候选，过滤常见 Fake-IP 地址 |
| 网卡 | [Linux 支持指定设备](https://github.com/FiloSottile/captive-browser/blob/9c707dc32afc6e4146e19b43a3406329c64b6f3c/bind_device_linux.go)，[非 Linux 实现返回不支持](https://github.com/FiloSottile/captive-browser/blob/9c707dc32afc6e4146e19b43a3406329c64b6f3c/bind_device_other.go)。读取 en0 的 DNS 无法保证连接走 en0 | [Swift 通道](../native/Dialer.swift) 对 DNS 和 TCP 套接字绑定 Wi-Fi 接口并回读校验 |
| 页面 | 由 Chrome 处理单次 HTTP 触发和页面跳转 | [共享脚本](../bin/wifi-fix) 检查 IP、域名、网关并识别多种跳转，只打开一个候选。原生应用使用[临时 WebKit 会话](../native/Portal.swift) |
| 完成条件 | 退出独立浏览器 | 在相同 Wi-Fi 上复核 HTTP 与校验证书的 HTTPS 响应，切网时丢弃原会话 |

## 对排障的意义

专用浏览器和探测器共用一条解析与连接路径，能减少“探测发现地址，浏览器却打不开”的情况。对照普通 DNS 与专用通道，可以判断问题出在哪条路径。TUN 路由、代理开关、解析结果和最终放行需要分别记录。强制过滤仍可能拦截已绑定网卡的连接，按组织的网络要求处理。

不需要改动系统认证助手或关闭系统完整性保护。实际检查方式见[使用与排障](direct-guide.md)。
