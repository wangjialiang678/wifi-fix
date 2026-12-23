# 认证流程与设计取舍

## 如何判断成功

等待 DHCP 就绪后，依次检查数字 IP、域名与网关的普通 HTTP 响应。支持 Location、HTTP Refresh、静态或受限拼接的 JavaScript、Meta Refresh、WISPr NextURL，也会识别部分内嵌表单。网关自身不一定提供网页。多地址探测最终最多只打开一个窗口。

原生应用用 WebKit 的临时数据存储和会话代理，源码脚本用 Chromium 临时配置。两者均由浏览器承载页面、表单、Cookie 和 TLS。只把主文档的加载事件算作页面加载。浏览器进程启动、子资源成功或失败均不足以判断联网。最终在同一 Wi-Fi 路径上检查 Apple HTTP 和启用证书验证的 HTTPS 响应。两项都通过才报告已联网。网络切换后旧会话作废。

## 代理和 VPN

| 环境 | 处理方式与限制 |
|---|---|
| 无代理、系统 HTTP/HTTPS、SOCKS、环境变量 | curl 显式指定本次回环 SOCKS5；隔离浏览器使用同一转发器。普通检查不写代理 |
| PAC、自动发现、固定 DNS | 认证专用通道使用 DHCP DNS 和网关候选。系统助手与普通浏览器未必走该通道 |
| TUN、全局路由、Fake-IP | DNS 的 UDP/TCP 和业务 TCP 都绑定物理 Wi-Fi 并核验绑定。过滤 198.18.0.0/15 的合成地址。若 DNS 劫持或过滤仍生效，可能拿不到可用地址 |
| 企业 VPN、强制代理、网络扩展 | 即使绑定接口也可能被过滤。尊重组织策略，保留诊断信息并联系管理员 |

系统代理、代理客户端的规则/全局模式和 TUN 虚拟网卡是不同维度。发现 utun 不足以确认具体客户端正在接管流量。深度诊断包含系统路径对照，不能仅凭对照失败判定认证通道失败。

关于 DHCP DNS、独立浏览器与物理网卡绑定各自解决的问题，参见 [captive-browser 源码对照](captive-browser.md)。诊断字段见[使用与排障](direct-guide.md#看懂代理环境)。

## 事件接口 v1

`wifi-fix --events-json` 在标准输出逐行写 JSON。每条包含 version、run_id、code、elapsed（秒）。最后一条 finished 另含 exit_code、result、page、access、restore、proxy_verify。按 run_id 归组，忽略未知事件。缺少终态或进程退出码不一致时不得报告成功。诊断模式可用 `wifi-fix --events-json --diagnose`，不会打开页面。

- checking → waiting-dhcp（可选）→ probing → retrying（可选）
- portal-found → window-started → page-loaded / page-failed / page-unconfirmed
- access-verified / access-unconfirmed → finished

诊断、无入口、环境异常、已联网和切网会走其他分支。已联网可直接结束。网络配置写回和有效代理回读分别记录，即使写回成功也可能未生效。

## 维护边界

命令行负责发现、窗口、验证、网络事务和跨进程锁。macOS 应用只启动固定的普通检查或诊断，展示白名单状态。宿主只发送固定菜单动作。平台特有实现包括 Darwin 绑定、网络服务查询、WebKit 认证窗口及可选浏览器进程管道。其他平台可复用事件语义和合成用例，仍需独立验证网卡、DNS 与浏览器行为。
