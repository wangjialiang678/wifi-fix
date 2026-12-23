import AppKit
import Darwin

// Private line protocol. Only the parent pipe carries a portal URL. Keep the
// CLI and diagnostics independent of the window server until OPEN arrives.
private func reply(_ line: String) {
    print(line)
    fflush(stdout)
}

@MainActor
private final class Session {
    let dialer: BoundDialer
    let relay: Relay
    let port: UInt16
    var window: Portal?

    init(_ arguments: [String]) throws {
        guard arguments.count >= 2 else { throw CocoaError(.fileReadInvalidFileName) }
        let dialer = try BoundDialer(device: arguments[0], source: arguments[1],
                                     servers: Array(arguments.dropFirst(2)))
        let relay = Relay { try dialer.connect(host: $0, port: $1) }
        self.dialer = dialer
        self.relay = relay
        port = try relay.start()
    }

    func command(_ line: String) {
        switch line {
        case "STATE":
            reply(window?.alive == true ? "alive" : "closed")
        case "STATS":
            let (connected, failed, bytes) = relay.stats()
            reply("\(connected) \(failed) \(bytes)")
        case _ where line == "DIAG" || line.hasPrefix("DIAG "):
            let host = line.count > 5 ? String(line.dropFirst(5)) : nil
            for detail in dialer.diagnostics(priority: host) { reply(detail) }
            reply("END")
        default:
            window?.close()
            relay.close()
            exit(0)
        }
    }

    func run() {
        reply("READY \(port)")
        while let line = readLine() {
            if line != "OPEN" { command(line); continue }
            guard readLine() == "webkit", let raw = readLine(), raw.utf8.count <= 65536,
                  let url = URL(string: raw), let scheme = url.scheme?.lowercased(),
                  ["http", "https"].contains(scheme), let host = url.host, !host.isEmpty,
                  url.user == nil, url.password == nil else {
                reply("unavailable")
                continue
            }
            let app = NSApplication.shared
            app.setActivationPolicy(.accessory)
            let portal = Portal()
            window = portal
            DispatchQueue.main.async { [self] in
                portal.open(url: url, port: port, report: reply)
            }
            // Only one OPEN is accepted. EOF also tears down the isolated session.
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                while let next = readLine() {
                    DispatchQueue.main.async { self.command(next) }
                }
                DispatchQueue.main.async { self.command("STOP") }
            }
            app.run()
            break
        }
        relay.close()
    }
}

#if STANDALONE
let transportArguments = Standalone.dispatch()
#else
let transportArguments = Array(CommandLine.arguments.dropFirst())
#endif

signal(SIGPIPE, SIG_IGN)
alarm(900)
MainActor.assumeIsolated {
    do {
        try Session(transportArguments).run()
    } catch {
        exit(1)
    }
}
