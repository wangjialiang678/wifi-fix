# AGENTS.md

## Project purpose

`wifi-fix` is a macOS-only captive-portal recovery tool for hotel, airport, and cafe Wi-Fi. Its job is to discover and open the network's real login URL, not to bypass authentication or usage terms.

## Canonical files

- Runtime: `bin/wifi-fix`, `bin/wifi_transport.py`, `bin/wifi_snapshot.zsh`
- Swift transport and ephemeral WebKit portal: `native/` (macOS 14+). Standalone source CLI uses Python/Chromium.
- Standalone native CLI: `cli/` embeds the shared scripts and the Swift transport. Never load sidecars from the download directory.
- Menu bar application: `apps/macos/`
- Installer: `install.sh`
- Tests: `tests/test.sh`
- Anonymized design rationale: `docs/lessons-learned.md`
- Direct operating and diagnosis guide: `docs/direct-guide.md`
- Hotel Wi-Fi with Clash, Surge or VPNs: [user guide](docs/proxy-guide.md) and [agent troubleshooting](docs/agent-api.md#代理环境下的-agent-排障)

## Required behavior

- 普通运行和诊断只读网络配置。认证探测和认证窗口单独直连；系统级修复仅由显式 `--repair` 触发。
- Open at most one browser page per run.
- Probe both hostnames and IP addresses over plain HTTP with system proxies bypassed.
- Preserve support for HTTP Location/Refresh, JavaScript redirects, Meta Refresh, and WISPr NextURL.
- Run deep diagnostics automatically when no portal is found.
- 探测前等待 DHCP 就绪。需要更新租约时操作常规 Wi-Fi 服务，避免创建脱离服务配置的临时 DHCP 主服务。
- 显式修复前备份受影响的设置，兼容已有的 `--restore` 备份；恢复代理后用 `scutil --proxy` 核对实际生效值。
- Treat repair as a transaction: wait for authentication after opening one portal, then automatically restore the saved proxy and DNS state. Also restore on timeout, network change, or interrupted waiting unless explicitly disabled.
- Never write raw Wi-Fi names or URL query values to the shareable log.
- Raw response evidence must remain outside the repository and user-readable only.
- Keep the default terminal experience concise and task-oriented; write technical detail to the log and expose it with `--verbose`.

## Verification

Run:

```bash
zsh tests/test.sh
make all
make test-cli
make app
```

For a real-network check, use `wifi-fix --diagnose`; it does not open a browser or modify settings. Never use `--repair` during testing without explicitly intending to change the current Mac's network settings.

## Continuity and privacy

- If a local companion archive `../wifi-fix-private/README.md` exists, read its index and current handoff before changing behavior. It is optional. A clean checkout must build and test without it.
- After a new incident, failed approach, decision or field check, append a dated note to that archive and update its handoff. Record the active version and entry point, proxy and TUN modes separately, observed stages, evidence references, uncertain causes, change, test counts and remaining risks. Do not copy secrets, raw responses or chat transcripts into Git.
- Publish reusable lessons as anonymized rules and synthetic tests only. Keep the app, CLI, and optional host on one event protocol. Do not infer verified Internet access from a launched window, a loaded page or a diagnostic exit code.
