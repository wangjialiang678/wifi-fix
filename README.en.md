# Wi-Fi Fix for macOS

Connected to hotel, airport or café Wi-Fi but missing the sign-in page? Wi-Fi Fix finds the network’s login URL, opens at most one sign-in window and checks Internet access after you sign in.

[中文](README.md) · [Agent API](docs/agent-api.md) · [Privacy](SECURITY.md) · [License](LICENSE)

## Download v2.0.0-beta.1

**macOS 14 or later on Apple Silicon.** Choose one package. Both use system WebKit and need no extra browser, Python or developer tools. These downloads do not support Intel Macs or Windows.

| Download | Use it for | Extracts to |
| --- | --- | --- |
| [Menu bar app · GUI ZIP](https://github.com/wangjialiang678/wifi-fix/releases/download/v2.0.0-beta.1/Wi-Fi-Fix-2.0.0-beta.1-gui-macOS-arm64.zip) | Click to check and see live progress | `Wi-Fi Fix.app` |
| [Single executable · CLI ZIP](https://github.com/wangjialiang678/wifi-fix/releases/download/v2.0.0-beta.1/Wi-Fi-Fix-2.0.0-beta.1-cli-macOS-arm64.zip) | Terminal, scripts and AI agents | `wifi-fix` |

[Release notes](https://github.com/wangjialiang678/wifi-fix/releases/tag/v2.0.0-beta.1) · [SHA-256 checksums](https://github.com/wangjialiang678/wifi-fix/releases/download/v2.0.0-beta.1/SHA256SUMS)

Download and test before traveling. Both beta builds are ad hoc signed and have not been notarized by Apple. macOS may block the first launch. Check the source and review [Apple’s guidance](https://support.apple.com/en-us/102445). To verify a ZIP, run `shasum -a 256 filename.zip` and compare the result with the checksums above.

## Menu bar app

1. Extract the GUI ZIP, move `Wi-Fi Fix.app` to Applications and open it. The interface is in Chinese.
2. Connect to Wi-Fi and select **开始检查** (Start check) from the menu bar. If already online, the check ends without opening a page.
3. Verify the site and sign in. The floating panel shows the current step, elapsed time and result. Hide it without stopping the check, then reopen it from the menu.
4. Expand **本次运行详情** for progress history or open **本次日志** for the current log. Choose **仅诊断** for diagnostics without opening a page.

A compatible MacSleep host provides these actions under **网络工具** while it is running. Quitting the host restores the standalone icon.

## Standalone CLI

Extract the CLI ZIP and open Terminal in the folder containing `wifi-fix`. No app installation is required. Keep Terminal open while signing in. The default wait is about 180 seconds.

```sh
./wifi-fix                # Find the portal, open it and check Internet access
./wifi-fix --diagnose     # Run diagnostics without opening a page
./wifi-fix --verbose      # Show technical details during a check
./wifi-fix --help         # List options
```

If the executable bit is missing, verify the download first and run `chmod +x ./wifi-fix`. In normal mode exit code `0` means verified, `2` means unconfirmed and `1` means an error or a busy session. In diagnostic mode exit code `0` only means diagnostics completed.

For automation, run `./wifi-fix --events-json --diagnose` for newline-delimited JSON. Inspect the embedded script with `./wifi-fix --print-script`. See the [Agent API](docs/agent-api.md).

## Network settings and privacy

If the hotel sign-in window is missing with Clash, Surge or a VPN enabled, keep your settings and choose **开始检查** (Start check) first. Wi-Fi Fix leaves client rules alone. See the [optional Clash and Surge examples (Chinese)](docs/proxy-guide.md) for troubleshooting automatic sign-in prompts.

Ordinary checks and diagnostics leave system settings unchanged. TUN, VPN or network policies can affect connectivity. The tool cannot bypass sign-in, fees or usage terms. Stop at certificate warnings. Advanced `--repair` requires administrator access, changes settings and can interrupt connectivity. Use `--restore` to retry a failed restore.

Review **复制摘要** (Copy summary) before sharing. Keep logs, responses, snapshots and sign-in links private. Restore pending settings before removing the command or quitting and removing the app. Logs and backups are retained separately.

## Build from source

With Apple command line developer tools installed, run `make cli` or `make app` at the repository root. The output is `build/cli/wifi-fix` or `build/Wi-Fi Fix.app`. Run `make test-cli` for standalone checks and `make all` for offline regression tests with Python 3 and OpenSSL. See the [build guide](apps/macos/README.md).

If the app is installed, `./install.sh --app` links its internal command into `~/.local/bin`. Running the unbuilt `./bin/wifi-fix` script or using `./install.sh` without flags uses the compatibility backend, which needs Python 3.9+ and a Chromium browser.
