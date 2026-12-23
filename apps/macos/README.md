# Wi-Fi Fix.app

macOS 14+, Swift 5 language mode. Run commands at the repository root.

```sh
make all
make app
open "build/Wi-Fi Fix.app"
```

The build uses Apple frameworks, the system CLI tools and a Swift transport. No Python, third-party browser, package manager or download is needed to run the resulting app. Source-only CLI users can still use the Python/Chromium backend. Keep the bundle intact. Local ad hoc signatures are for testing. Before distribution verify Developer ID signatures, notarization, CPU architecture and first launch on a clean Mac.

Use the bundled CLI directly at `Wi-Fi Fix.app/Contents/Resources/bin/wifi-fix` or run `./install.sh --app` after installing the app in Applications. The latter links the CLI to the installed bundle and backs up any old launcher. See [Agent integration](../../docs/agent-api.md).

## Manual checks

- Use `open -n "build/Wi-Fi Fix.app" --args --demo` with the installed app closed to simulate progress without network access. Quit the demo before testing real checks.
- Install in ~/Applications or /Applications. Check standalone mode first. With a compatible MacSleep host, check that the standalone icon hides, the host reopens the panel, and quitting the host restores the icon.
- Verify hiding, showing, stopping, safe summary, same-run log access and simultaneous CLI activity. Only explicit CLI commands may change network configuration.

The host announces protocol 1 via the WiFiFixHostProtocol integer in its Info.plist. Fixed local messages under org.wififix cover queryHost, hostReady, hostGone, show and start. The host does not transmit URLs, arguments or credentials. Distributed notifications do not authenticate senders. They must never enable repair, authorization or arbitrary commands.
