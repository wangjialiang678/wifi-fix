# Wi-Fi Fix for macOS

Connected to public Wi-Fi but missing the sign-in page? Wi-Fi Fix looks for the portal advertised by the network, opens at most one login window and verifies Internet access over Wi-Fi. It does not bypass authentication, fees or usage terms.

[中文](README.md) · [Privacy](SECURITY.md) · [License](LICENSE)

**Beta, macOS 14+.** Both the standalone command and menu bar app use system WebKit. No Python or additional browser is required. Never bypass a certificate warning.

## Standalone CLI

Extract the matching macOS archive and run `./wifi-fix` in Terminal. No app installation is required. Use `./wifi-fix --diagnose` for diagnostics only or `./wifi-fix --events-json --diagnose` for machine-readable events. Keep Terminal open during sign-in. Local beta builds are ad hoc signed and not notarized.

With Apple command line developer tools installed, run `make cli` to build `build/cli/wifi-fix`. Copy just that executable. It contains the shared zsh logic, snapshot parser and native WebKit transport. Inspect the embedded script using `./wifi-fix --print-script`. Run `make test-cli` for offline standalone checks.

## Menu bar

With the Xcode command line tools installed, run `make app` and open `build/Wi-Fi Fix.app`. The [build guide](apps/macos/README.md) covers offline packaging. Local builds are ad hoc signed and not notarized. The current interface is in Chinese.

Select **开始检查** to check the connection or **仅诊断** for diagnostics without opening a page. Hiding the progress window keeps the session running. A compatible MacSleep host can provide the menu instead. Quitting the host restores the standalone icon.

## Other CLI options

After installing the app, run `./install.sh --app` to link its built-in CLI. See [Agent API](docs/agent-api.md). The alternative source-only CLI needs Python 3.9+ and a Chromium browser. Keep all three source files in bin together. Run `./bin/wifi-fix` from this directory or install with `./install.sh` and run `wifi-fix`. Leave the terminal open while signing in. The default wait is about 180 seconds. In normal mode exit 0 means verified, 2 means unconfirmed, and 1 means an error or a busy session. For `--diagnose`, a successful exit only means diagnostics completed.

Ordinary checks do not change system settings. Advanced `--repair` requires administrator access, can interrupt connectivity and normally restores the saved settings after the session. Use `--restore` to retry a failed restore. A successful write does not guarantee that the system selected the restored proxy.

## Privacy and removal

Use **复制摘要** to preview a summary in a local editor before sharing. Keep logs, responses, snapshots, and sign-in links private. See [SECURITY.md](SECURITY.md). Restore any pending changes before removing the app. Quit the app and move it to Trash. Move the three installed CLI files out of ~/.local/bin if no longer needed. Logs and backups are retained separately.

Run `make all` for offline tests. Windows is not currently supported.
