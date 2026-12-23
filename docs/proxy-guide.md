# 开着 Clash、Surge 或 VPN，酒店 Wi-Fi 没弹出登录页怎么办？

**现在就要上网？** 保持当前代理和 TUN 设置，连上酒店 Wi-Fi，点 Wi-Fi Fix 的 **开始检查**，或运行 `wifi-fix`。如果打开了可信的酒店登录页，按页面提示操作，等工具确认联网。遇到证书警告请停止并向酒店核实。

只想检查网络时选 **仅诊断** 或运行 `wifi-fix --diagnose`。这个模式不会弹窗。使用刚解压的单文件版时，把命令写成 `./wifi-fix --diagnose`。

## 什么时候值得改规则

| 现场现象 | 下一步 |
|---|---|
| 系统没弹窗，Wi-Fi Fix 可以登录 | 本次可以到此结束。经常遇到时，再检查系统探测请求的分流 |
| Wi-Fi Fix 提示已联网 | 无需重复登录。这次无法验证未认证时能否自动弹窗 |
| 探测已直连，登录页仍打不开 | 查看跳转后的目标是否也能直连、能否解析。酒店可能使用另一域名或内网 IP |
| 多个应用都无法联网，或存在强制 VPN | 核对 Wi-Fi 是否已取得地址。优先使用客户端的公共网络登录功能，受管理设备请联系管理员 |

macOS 初次加入网络时通常会主动探测。传统酒店网关可能拦截普通 HTTP 请求，引导浏览器访问登录页。部分网络会通过 DHCP 或 IPv6 通告认证信息。[Apple 对认证网络的说明](https://developer.apple.com/news/?id=q78sq5rv)

- `captive.apple.com` 是 [Apple 的联网检测主机](https://support.apple.com/zh-cn/101555)。Wi-Fi Fix 也会使用它。
- `neverssl.com` 和 `httpforever.com` 是 Wi-Fi Fix 按需尝试的 HTTP 目标，也可以在浏览器手动访问。写入分流规则不会让 Mac 自动访问它们。
- 酒店决定实际登录地址。首个请求直连后，后续跳转仍会单独匹配规则。不要长期保存带会话参数的登录链接。

## 可选的个人分流规则

以下示例针对 **macOS 系统自动弹窗**。Wi-Fi Fix 自己使用独立的探测和认证通道，不要求先配置这些规则。先备份当前配置，在规则模式下查看客户端请求记录。如果检测流量已经直连，跳过重复规则。

先试一个域名。如果客户端确实接管了认证进程，且该请求被送往远端节点，再逐条试进程规则。将例外放在会抢先匹配的宽泛规则之前，保留原有企业网络策略。**每条直连例外都会让匹配的流量不经远端代理出口。**

### Clash Verge Rev 与 Mihomo

右键当前订阅，选择「编辑规则」，将需要的条目加入前置规则。下方展示的是规则列表项。使用图形编辑器时逐条填写，无需粘贴 YAML 的列表前缀或覆盖整份订阅。[Clash Verge 规则编辑](https://www.clashverge.dev/guide/rules.html) · [Mihomo 匹配语法](https://wiki.metacubex.one/config/rules/)

```yaml
- DOMAIN,captive.apple.com,DIRECT
```

可选的进程规则。先确认本机路径和客户端实际识别的进程，进程识别关闭时不会按预期匹配。[Mihomo 进程识别设置](https://wiki.metacubex.one/config/general/)

```yaml
- PROCESS-PATH,/usr/libexec/captiveagent,DIRECT
- PROCESS-PATH,/System/Library/CoreServices/Captive Network Assistant.app/Contents/MacOS/Captive Network Assistant,DIRECT
```

如果普通检测查询返回 Fake-IP 且影响了系统登录，可先对照实际解析结果。在 `fake-ip-filter-mode: blacklist` 下，可把 `captive.apple.com` 追加到现有 `dns.fake-ip-filter`，保留其他条目。白名单和规则模式的语义不同，不能照搬。该例外只影响地址分配，酒店内部域名可能仍需要酒店 DNS。不要覆盖整套 DNS 设置。[Mihomo DNS 说明](https://wiki.metacubex.one/config/dns/)

### Surge Mac

在现有配置的 `[Rule]` 区域按需添加。先试第一条。后两条采用 Surge 的完整路径匹配写法。[Surge 规则顺序](https://manual.nssurge.com/rules/overview.html) · [进程匹配](https://manual.nssurge.com/rules/process.html)

```ini
DOMAIN,captive.apple.com,DIRECT
PROCESS-NAME,/usr/libexec/captiveagent,DIRECT
PROCESS-NAME,/System/Library/CoreServices/Captive Network Assistant.app/Contents/MacOS/Captive Network Assistant,DIRECT
```

Surge Mac 6.13.0 起，若查看请求时发现页面流量归属于 WebKit，可尝试在最后一条末尾追加 `,include-children`。它依赖 macOS 对进程归属的判断，共享服务等情况仍可能漏掉。不要把整个 `com.apple.WebKit.Networking` 设为直连，否则其他应用的网页流量也可能受影响。

## 怎样确认有效

1. 保存后核对当前生效的配置、规则顺序和最终出口。订阅更新后再检查一次。系统代理、TUN 或增强模式、DNS 是不同设置。部分系统认证流量可能绕过 VPN 隧道，未看到记录也不能证明某条规则生效。[Apple VPN 路由说明](https://developer.apple.com/documentation/networkextension/nevpnprotocol/includeallnetworks)
2. 如果酒店入口使用私网 IP，先看有无更早的公司内网规则。只对确有需要且允许直连的地址做例外。不要为一次登录把整个 `10.0.0.0/8` 改为直连或代理，也不要让所有 HTTP 流量直连。
3. 在下一次尚未登录的网络上，先观察 macOS 是否自行弹窗，再按需运行 Wi-Fi Fix。将规则命中、窗口显示、页面加载和最终联网分别记录。已登录网络上的成功探测无法验证自动弹窗。
4. 若无改善或影响其他应用，撤回新增条目，恢复备份并复核代理。Wi-Fi Fix 的 `--restore` 不负责撤销客户端规则。

**验证范围**　Clash 的域名分流和 Fake-IP 例外可在已联网环境核对。以上进程规则及 Surge 示例仍需在具体客户端和未认证网络上验证。其他 VPN 请按厂商的公共 Wi-Fi 登录流程操作，不要套用这些语法。

[看懂代理环境](direct-guide.md#看懂代理环境) · [Agent 排障步骤](agent-api.md#代理环境下的-agent-排障) · [现场验证清单](verification.md)
