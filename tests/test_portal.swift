import AppKit
import Darwin
import Foundation
import WebKit

// Run with `make test-portal` on macOS 14 in an active GUI session. This test
// uses a TEST-NET address and a socketpair-backed HTTP fixture; it never dials
// the address over a real network.

private enum FixtureError: Error {
    case socketPair
    case unexpectedEndpoint
}

private final class HTTPFixture {
    private let lock = NSLock()
    private let workers = DispatchQueue(label: "wifi-fix.portal-test.http", attributes: .concurrent)
    private let expectedHost: String
    private var dialCount = 0
    private var unexpectedTargets = 0
    private var targetHosts: [String] = []
    private var mainRequests = 0
    private var childRequests = 0
    private var sawQuery = false
    private let queryCanary: String

    init(expectedHost: String, queryCanary: String) {
        self.expectedHost = expectedHost
        self.queryCanary = queryCanary
    }

    func dial(host: String, port: UInt16) throws -> Int32 {
        lock.lock()
        targetHosts.append(host)
        if host != expectedHost || port != 80 {
            unexpectedTargets += 1
            lock.unlock()
            throw FixtureError.unexpectedEndpoint
        }
        lock.unlock()

        var pair: [Int32] = [0, 0]
        let result = pair.withUnsafeMutableBufferPointer { buffer in
            socketpair(AF_UNIX, SOCK_STREAM, 0, buffer.baseAddress)
        }
        guard result == 0 else { throw FixtureError.socketPair }

        lock.lock()
        dialCount += 1
        lock.unlock()

        let relaySide = pair[0]
        let serverSide = pair[1]
        workers.async { [weak self] in
            guard let self else {
                Darwin.close(serverSide)
                return
            }
            self.serve(serverSide)
        }
        // Relay owns the returned descriptor and closes it with the SOCKS session.
        return relaySide
    }

    func snapshot() -> (dialCount: Int, unexpectedTargets: Int, targetHosts: [String],
                        mainRequests: Int, childRequests: Int, sawQuery: Bool) {
        lock.lock()
        defer { lock.unlock() }
        return (dialCount, unexpectedTargets, targetHosts, mainRequests, childRequests, sawQuery)
    }

    private func serve(_ fd: Int32) {
        defer { Darwin.close(fd) }
        var timeout = timeval(tv_sec: 3, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout,
                       socklen_t(MemoryLayout<timeval>.size))
        var noSignal: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSignal,
                       socklen_t(MemoryLayout<Int32>.size))

        let terminator = Data("\r\n\r\n".utf8)
        var request = Data()
        while request.range(of: terminator) == nil && request.count < 65_536 {
            var bytes = [UInt8](repeating: 0, count: 4096)
            let count = bytes.withUnsafeMutableBytes { buffer in
                recv(fd, buffer.baseAddress, buffer.count, 0)
            }
            guard count > 0 else { return }
            request.append(contentsOf: bytes.prefix(count))
        }

        guard let header = String(data: request, encoding: .utf8),
              let requestLine = header.components(separatedBy: "\r\n").first else { return }
        let fields = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        guard fields.count >= 2 else { return }
        let target = String(fields[1])
        let path = target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
        let isChild = path == "/child"

        lock.lock()
        if isChild {
            childRequests += 1
        } else if path == "/portal" {
            mainRequests += 1
            sawQuery = target.contains(queryCanary)
        }
        lock.unlock()

        let body = isChild
            ? "<!doctype html><title>fixture child</title><p>child frame</p>"
            : "<!doctype html><title>fixture portal</title><iframe src=\"/child\"></iframe>"
        let response = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
        let data = Data(response.utf8)
        data.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            var offset = 0
            while offset < buffer.count {
                let count = send(fd, base.advanced(by: offset), buffer.count - offset, 0)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { return }
                offset += count
            }
        }
    }
}

@MainActor
@main
private struct PortalRegressionTests {
    private static var assertions = 0

    static func main() {
        let hardTimeout = DispatchWorkItem { Darwin._exit(124) }
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 15,
                                                              execute: hardTimeout)
        defer { hardTimeout.cancel() }

        let application = NSApplication.shared
        _ = application.setActivationPolicy(.accessory)

        let domainMode = ProcessInfo.processInfo.environment["WIFI_FIX_TEST_DOMAIN"] == "1"
        let expectedHost = domainMode ? "captive-portal.test" : "192.0.2.55"
        let queryCanary = "portal-test-query-7d4c"
        let fixture = HTTPFixture(expectedHost: expectedHost, queryCanary: queryCanary)
        let expectedRelay = Relay { host, port in try fixture.dial(host: host, port: port) }
        let decoyRelay = Relay { host, port in try fixture.dial(host: host, port: port) }
        var portal: Portal? = Portal(activate: false)
        defer {
            portal?.close()
            expectedRelay.close()
            decoyRelay.close()
        }

        do {
            let expectedPort = try expectedRelay.start()
            let decoyPort = try decoyRelay.start()
            expect(expectedPort != decoyPort, "test uses distinct SOCKS ports")

            let url = URL(string: "http://\(expectedHost)/portal?token=\(queryCanary)")!
            var reports: [String] = []
            portal?.open(url: url, port: expectedPort) { reports.append($0) }

            let deadline = ProcessInfo.processInfo.systemUptime + 10
            while !reports.contains("loaded") && ProcessInfo.processInfo.systemUptime < deadline {
                _ = RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.025))
            }

            expect(reports.contains("loaded"), "WKWebView loads the injected HTTP 200 main page")
            expect(reports.filter { $0 == "started" }.count == 1, "started is reported exactly once")
            expect(reports.filter { $0 == "loaded" }.count == 1, "loaded is reported exactly once for the main page")
            expect(reports == ["started", "loaded"], "only fixed lifecycle states reach the report callback")

            let (expectedConnections, _, expectedBytes) = expectedRelay.stats()
            let (decoyConnections, _, _) = decoyRelay.stats()
            let snapshot = fixture.snapshot()
            expect(expectedConnections > 0 && expectedBytes > 0,
                   "WebKit traffic passes through the specified SOCKS relay")
            expect(decoyConnections == 0, "the decoy SOCKS relay receives no traffic")
            expect(snapshot.dialCount > 0 && snapshot.unexpectedTargets == 0,
                   "Relay only injects the reserved test destination")
            expect(snapshot.targetHosts.contains(expectedHost) && snapshot.targetHosts.allSatisfy { $0 == expectedHost },
                   domainMode ? "SOCKS dial receives the exact test domain" : "SOCKS dial receives the test IP")
            expect(snapshot.mainRequests > 0 && snapshot.childRequests > 0,
                   "the main page and iframe both use the injected HTTP fixture")
            expect(snapshot.sawQuery, "the fixture receives the test URL query locally")
            expect(reports.allSatisfy { !$0.contains(queryCanary) },
                   "the URL query does not leak through progress reports")
            expect(!application.windows.contains {
                $0.title.contains(queryCanary) || $0.subtitle.contains(queryCanary)
            }, "the URL query does not appear in window titles")

            let completedReports = reports
            portal?.close()
            expect(portal?.alive == false, "close removes the real portal window")
            _ = RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.05))
            expect(reports == completedReports, "closing after load does not duplicate the terminal report")
        } catch {
            fail("could not start local SOCKS relay")
        }

        print("Portal regression (\(domainMode ? "domain" : "IP")): \(assertions) assertions")
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        assertions += 1
        guard condition() else { fail(message) }
    }

    private static func fail(_ message: String) -> Never {
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }
}
