# AGENTS.md

## Project purpose

`wifi-fix` is a macOS-only captive-portal recovery tool for hotel, airport, and cafe Wi-Fi. Its job is to discover and open the network's real login URL, not to bypass authentication or usage terms.

## Canonical files

- Runtime: `bin/wifi-fix`
- Installer: `install.sh`
- Tests: `tests/test.sh`
- Full incident history and design rationale: `docs/lessons-learned.md`
- Direct operating and diagnosis guide: `docs/direct-guide.md`

## Required behavior

- Keep the default path fast. Automatic mutation is allowed only after a recent captiveagent log proves the local-proxy/interface conflict; always back up first.
- Open at most one browser page per run.
- Probe both hostnames and IP addresses over plain HTTP with system proxies bypassed.
- Preserve support for HTTP Location/Refresh, JavaScript redirects, Meta Refresh, and WISPr NextURL.
- Run deep diagnostics automatically when no portal is found.
- Wait for DHCP before probing, and relaunch the macOS captive flow after repairing a proven proxy conflict.
- Back up network settings before `--repair`; keep `--restore` working.
- Never write raw Wi-Fi names or URL query values to the shareable log.
- Raw response evidence must remain outside the repository and user-readable only.

## Verification

Run:

```bash
zsh tests/test.sh
```

For a real-network check, use `wifi-fix --diagnose`; it does not open a browser or modify settings. Never use `--repair` during testing without explicitly intending to change the current Mac's network settings.
