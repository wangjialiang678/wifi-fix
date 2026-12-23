import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, ObservableObject, NSMenuDelegate {
    @Published var progress = ProgressState()
    @Published var expanded = false
    @Published private(set) var hosted = false
    @Published private(set) var pinned = UserDefaults.standard.bool(forKey: "showStandaloneIcon")
    let demo = CommandLine.arguments.contains("--demo")
    @Published var logUnavailable = false
    private var host: NSRunningApplication?
    private lazy var panel = FloatingPanel(app: self)
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private var process: Process?
    private var timer: Timer?
    private var started = ProcessInfo.processInfo.systemUptime
    private var quitting = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        item.button?.image = NSImage(systemSymbolName: "wifi.circle", accessibilityDescription: "Wi-Fi Fix")
        item.button?.toolTip = "Wi-Fi Fix"
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        if !demo {
            let center = DistributedNotificationCenter.default()
            for action in ["hostReady", "hostGone", "start", "show"] {
                center.addObserver(self, selector: #selector(hostMessage(_:)),
                                   name: Notification.Name("org.wififix." + action), object: nil,
                                   suspensionBehavior: .deliverImmediately)
            }
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(hostTerminated(_:)),
                name: NSWorkspace.didTerminateApplicationNotification, object: nil)
            center.postNotificationName(Notification.Name("org.wififix.queryHost"), object: nil,
                                        userInfo: nil, deliverImmediately: true)
        }
        if demo || CommandLine.arguments.contains("--start") { start() } else { show() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        show()
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard process != nil else { return .terminateNow }
        quitting = true
        stop()
        return .terminateLater
    }

    @objc private func hostTerminated(_ note: Notification) {
        guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              app == host else { return }
        setHost(nil)
    }

    @objc private func hostMessage(_ note: Notification) {
        guard note.object == nil, note.userInfo?.isEmpty != false else { return }
        if note.name.rawValue == "org.wififix.hostGone" { setHost(nil); return }
        guard let app = NSWorkspace.shared.runningApplications.first(where: { candidate in
            guard !candidate.isTerminated, let url = candidate.bundleURL,
                  url.lastPathComponent == "MacSleep.app",
                  candidate.executableURL?.lastPathComponent == "MacSleep" else { return false }
            return Bundle(url: url)?.object(forInfoDictionaryKey: "WiFiFixHostProtocol") as? Int == 1
        }) else { setHost(nil); return }
        switch note.name.rawValue {
        case "org.wififix.hostReady": setHost(app)
        case "org.wififix.show": show()
        case "org.wififix.start" where app == host:
            if progress.running || ProcessInfo.processInfo.systemUptime - started < 1.5 && !progress.history.isEmpty {
                show()
            } else {
                start()
            }
        default: break
        }
    }

    private func setHost(_ app: NSRunningApplication?) {
        host = app
        hosted = app != nil && !pinned
        item.isVisible = !hosted
    }

    func restoreIcon() { setPinned(true) }
    func followHost() { setPinned(false) }
    private func setPinned(_ value: Bool) {
        pinned = value
        UserDefaults.standard.set(value, forKey: "showStandaloneIcon")
        setHost(host)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ title: String, _ selector: Selector) {
            menu.addItem(withTitle: title, action: selector, keyEquivalent: "").target = self
        }
        add(progress.history.isEmpty ? "显示 Wi-Fi Fix" : "\(progress.step.title) · \(stamp(progress.seconds))", #selector(show))
        menu.addItem(.separator())
        if progress.running {
            if !progress.stopping { add("停止检查", #selector(stop)) }
        } else {
            add("开始检查", #selector(start))
            add("仅诊断", #selector(diagnose))
        }
        if !progress.history.isEmpty { add("复制摘要", #selector(copySummary)) }
        if progress.logURL != nil { add("打开本次日志…", #selector(openLog)) }
        menu.addItem(.separator())
        add("退出 Wi-Fi Fix", #selector(quit))
    }

    @objc func quit() { NSApp.terminate(nil) }
    @objc func show() {
        panel.position(expanded: expanded, anchor: item.isVisible ? item.button?.window : nil)
        panel.orderFrontRegardless()
    }
    func hide() { panel.orderOut(nil) }
    func toggleDetails() {
        expanded.toggle()
        panel.position(expanded: expanded, anchor: panel)
    }
    @objc func copySummary() {
        let board = NSPasteboard.general
        board.clearContents()
        board.setString((demo ? "模拟演示\n" : "") + progress.summary, forType: .string)
    }

    @objc func openLog() {
        guard let file = progress.logURL else { return }
        let metadata = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        logUnavailable = metadata?.isRegularFile != true || metadata?.isSymbolicLink != false ||
            !NSWorkspace.shared.open(file)
        if logUnavailable { show() }
    }

    @objc func start() { begin(diagnosis: false) }
    @objc func diagnose() { begin(diagnosis: true) }

    private func begin(diagnosis: Bool) {
        guard !progress.running else { show(); return }
        started = ProcessInfo.processInfo.systemUptime
        logUnavailable = false
        progress = ProgressState()
        progress.diagnosis = diagnosis
        progress.running = true
        progress.advance("checking")
        show()
        timer = Timer(timeInterval: 0.5, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
        RunLoop.main.add(timer!, forMode: .common)
        if demo { return }
        do {
            try launch(diagnosis: diagnosis)
        } catch {
            progress.record(.unavailable)
            finish()
        }
    }

    @objc private func tick() {
        let elapsed = Int(ProcessInfo.processInfo.systemUptime - started)
        guard elapsed > progress.seconds else { return }
        progress.seconds = elapsed
        item.button?.toolTip = "\(progress.step.title) · \(stamp(elapsed))"
        guard demo else { return }
        let codes = progress.diagnosis
            ? ["checking", "waiting-dhcp", "probing", "diagnosing", "diagnosis-completed"]
            : ["checking", "waiting-dhcp", "probing", "portal-found", "window-started", "page-loaded", "access-verified"]
        let index = min(elapsed / 2, codes.count - 1)
        progress.advance(codes[index])
        if index == codes.count - 1 { finish() }
    }

    @objc func stop() {
        guard progress.running, !progress.stopping else { return }
        progress.stopping = true
        if let process {
            progress.record(.stopping)
            if process.isRunning { process.terminate() }
        } else {
            progress.record(.stopped)
            finish()
        }
    }

    private func finish() {
        timer?.invalidate()
        timer = nil
        process = nil
        progress.running = false
        item.button?.toolTip = progress.step.title
        if quitting { NSApp.reply(toApplicationShouldTerminate: true) }
    }

    private func launch(diagnosis: Bool) throws {
        guard let bin = Bundle.main.resourceURL?.appendingPathComponent("bin") else {
            throw CocoaError(.fileNoSuchFile)
        }
        let task = Process()
        let pipe = Pipe()
        task.executableURL = bin.appendingPathComponent("wifi-fix")
        task.arguments = diagnosis ? ["--events-json", "--diagnose"] : ["--events-json"]
        var env = ProcessInfo.processInfo.environment.filter {
            ["HOME", "USER", "LOGNAME", "TMPDIR", "LANG", "__CF_USER_TEXT_ENCODING"].contains($0.key)
        }
        env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
        task.environment = env
        task.standardInput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        task.standardOutput = pipe
        try task.run()
        process = task
        // Consume complete records off the main thread. Queue termination after
        // the final record, even if the process exits in the same read cycle.
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let decoder = JSONDecoder()
            var buffer = Data()
            while true {
                let chunk = pipe.fileHandleForReading.availableData
                if chunk.isEmpty { break }
                buffer.append(chunk)
                while let newline = buffer.firstIndex(of: 10) {
                    let record = buffer[..<newline]
                    if let event = try? decoder.decode(CheckEvent.self, from: record) {
                        DispatchQueue.main.async { [weak self] in self?.progress.receive(event) }
                    }
                    buffer.removeSubrange(...newline)
                }
            }
            task.waitUntilExit()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.process === task else { return }
                self.progress.complete(status: task.terminationStatus)
                self.finish()
            }
        }
    }
}

MainActor.assumeIsolated {
    let application = NSApplication.shared
    let delegate = AppDelegate()
    application.setActivationPolicy(.accessory)
    application.delegate = delegate
    withExtendedLifetime(delegate) { application.run() }
}
