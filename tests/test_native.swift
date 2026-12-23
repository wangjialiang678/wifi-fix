import Darwin
import Foundation

@main
struct NativeTests {
    private static var assertions = 0

    static func main() {
        do {
            try testIPAndHostValidation()
            try testDNSAnswersAndAliases()
            try testDNSQueryFallback()
            try testResolveFiltering()
            try testRelayDomainForwarding()
            try testRelayIPv4Forwarding()
            try testRelayFailurePaths()
            try testRelayTimeoutAndClose()
            print("Native tests: \(assertions) assertions")
        } catch {
            fputs("FAIL: native test threw \(error)\n", stderr)
            exit(1)
        }
    }

    private static func expect(_ condition: Bool, _ message: String) {
        assertions += 1
        guard condition else {
            fputs("FAIL: \(message)\n", stderr)
            exit(1)
        }
    }

    private static func expectThrows(_ message: String, _ body: () throws -> Void) {
        assertions += 1
        do {
            try body()
            fputs("FAIL: \(message) should throw\n", stderr)
            exit(1)
        } catch {
            // The input is expected to be rejected.
        }
    }

    private static func word(_ value: UInt16) -> [UInt8] {
        [UInt8(value >> 8), UInt8(truncatingIfNeeded: value)]
    }

    private static func addressBytes(_ address: String) -> [UInt8] {
        address.split(separator: ".").compactMap { UInt8($0) }
    }

    private static func resourceRecord(owner: [UInt8], type: UInt16, data: [UInt8]) -> [UInt8] {
        owner + word(type) + [0, 1, 0, 0, 0, 60] + word(UInt16(data.count)) + data
    }

    private static func dnsResponse(
        txid: UInt16,
        question: String,
        answers: [[UInt8]],
        flags: UInt16 = 0x8180
    ) throws -> [UInt8] {
        let encoded = try BoundDialer.wireName(question)
        var packet = word(txid)
        packet += word(flags)
        packet += word(1)
        packet += word(UInt16(answers.count))
        packet += [0, 0, 0, 0]
        packet += encoded
        packet += [0, 1, 0, 1]
        for answer in answers { packet += answer }
        return packet
    }

    private static func aRecord(owner: [UInt8], address: String) -> [UInt8] {
        resourceRecord(owner: owner, type: 1, data: addressBytes(address))
    }

    private static func connectLocal(_ port: UInt16) throws -> Int32 {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.ENFILE) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard result == 0 else {
            let code = errno
            Darwin.close(fd)
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .ECONNREFUSED)
        }
        try setTimeout(fd, seconds: 2)
        return fd
    }

    private static func setTimeout(_ fd: Int32, seconds: Int) throws {
        var timeout = timeval(tv_sec: seconds, tv_usec: 0)
        let result = withUnsafePointer(to: &timeout) {
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, $0, socklen_t(MemoryLayout<timeval>.size))
        }
        guard result == 0 else { throw POSIXError(.EIO) }
        var noSignal: Int32 = 1
        _ = withUnsafePointer(to: &noSignal) {
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, $0, socklen_t(MemoryLayout<Int32>.size))
        }
    }

    private static func socketPair() throws -> (Int32, Int32) {
        var pair: (Int32, Int32) = (-1, -1)
        let result = withUnsafeMutablePointer(to: &pair) { pointer in
            pointer.withMemoryRebound(to: Int32.self, capacity: 2) {
                Darwin.socketpair(AF_UNIX, SOCK_STREAM, 0, $0)
            }
        }
        guard result == 0 else { throw POSIXError(.EIO) }
        try setTimeout(pair.0, seconds: 2)
        try setTimeout(pair.1, seconds: 2)
        return pair
    }

    private static func sendAll(_ fd: Int32, _ bytes: [UInt8]) throws {
        try bytes.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let count = Darwin.send(fd, raw.baseAddress!.advanced(by: offset), raw.count - offset, 0)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw POSIXError(.EPIPE) }
                offset += count
            }
        }
    }

    private static func receiveExactly(_ fd: Int32, _ count: Int) throws -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: count)
        try bytes.withUnsafeMutableBytes { raw in
            var offset = 0
            while offset < count {
                let received = Darwin.recv(fd, raw.baseAddress!.advanced(by: offset), count - offset, 0)
                if received < 0 && errno == EINTR { continue }
                guard received > 0 else { throw POSIXError(received == 0 ? .ECONNRESET : .ETIMEDOUT) }
                offset += received
            }
        }
        return bytes
    }

    private static func expectEOF(_ fd: Int32, _ message: String) throws {
        var byte: UInt8 = 0
        let count = Darwin.recv(fd, &byte, 1, 0)
        expect(count == 0, message)
    }

    private static func greeting(_ fd: Int32, methods: [UInt8] = [0]) throws -> [UInt8] {
        try sendAll(fd, [5, UInt8(methods.count)] + methods)
        return try receiveExactly(fd, 2)
    }

    private static func domainRequest(_ host: String, port: UInt16) -> [UInt8] {
        let name = Array(host.utf8)
        return [5, 1, 0, 3, UInt8(name.count)] + name + word(port)
    }

    private static func ipv4Request(_ host: String, port: UInt16) -> [UInt8] {
        [5, 1, 0, 1] + addressBytes(host) + word(port)
    }

    private static func receiveReply(_ fd: Int32) throws -> [UInt8] {
        let header = try receiveExactly(fd, 4)
        switch header[3] {
        case 1:
            _ = try receiveExactly(fd, 6)
        case 3:
            let count = Int(try receiveExactly(fd, 1)[0])
            _ = try receiveExactly(fd, count + 2)
        case 4:
            _ = try receiveExactly(fd, 18)
        default:
            throw POSIXError(.EPROTO)
        }
        return Array(header.prefix(2))
    }

    private static func waitForStats(_ relay: Relay, connected: Int, failed: Int, bytes: Int) -> (Int, Int, Int) {
        for _ in 0..<200 {
            let stats = relay.stats()
            if stats.0 >= connected && stats.1 >= failed && stats.2 >= bytes { return stats }
            usleep(5_000)
        }
        return relay.stats()
    }

    private static func testIPAndHostValidation() throws {
        for accepted in ["10.2.3.4", "192.0.2.9", "203.0.113.7"] {
            expect(BoundDialer.usableIP(accepted), "usable IPv4 accepted: \(accepted)")
        }
        for rejected in ["0.1.2.3", "127.0.0.1", "169.254.2.3", "198.18.0.1", "198.19.255.2",
                         "224.0.0.1", "240.0.0.1", "192.168.001.1", "::1", "not-an-ip"] {
            expect(!BoundDialer.usableIP(rejected), "non-usable IPv4 rejected: \(rejected)")
        }
        expect(try BoundDialer.normalizeHost("PoRTal.Example.") == "portal.example",
               "host normalization lowercases and strips one final dot")
        expect(try BoundDialer.wireName("AB.c") == [2, 97, 98, 1, 99, 0],
               "wire name uses normalized DNS labels")
        for invalid in ["", "a..b", "-edge.example", "edge-.example", "bad name.example", "münich.example"] {
            expectThrows("invalid host \(invalid)") { _ = try BoundDialer.normalizeHost(invalid) }
        }
        expectThrows("oversized host") {
            _ = try BoundDialer.normalizeHost(String(repeating: "a", count: 254))
        }
    }

    private static func testDNSAnswersAndAliases() throws {
        let txid: UInt16 = 0x4a31
        let questionOwner: [UInt8] = [0xc0, 0x0c]
        let finalOwner = try BoundDialer.wireName("edge.example")
        let cname = resourceRecord(owner: questionOwner, type: 5, data: finalOwner)
        let records = [
            cname,
            aRecord(owner: finalOwner, address: "192.0.2.44"),
            aRecord(owner: finalOwner, address: "192.0.2.44"),
            aRecord(owner: try BoundDialer.wireName("unrelated.example"), address: "8.8.8.8"),
            aRecord(owner: finalOwner, address: "198.18.0.1")
        ]
        let packet = try dnsResponse(txid: txid, question: "Portal.Example", answers: records)
        let answers = try BoundDialer.dnsAnswers(packet, txid: txid, name: "portal.example")
        expect(answers == ["192.0.2.44", "198.18.0.1"],
               "CNAME follows the exact final owner, deduplicates A records, and preserves raw Fake-IP")

        expectThrows("wrong DNS transaction ID") {
            _ = try BoundDialer.dnsAnswers(packet, txid: txid &+ 1, name: "portal.example")
        }
        expectThrows("wrong DNS question name") {
            _ = try BoundDialer.dnsAnswers(packet, txid: txid, name: "other.example")
        }
        expectThrows("truncated DNS packet") {
            _ = try BoundDialer.dnsAnswers(Array(packet.dropLast()), txid: txid, name: "portal.example")
        }

        let loop = [
            resourceRecord(owner: questionOwner, type: 5, data: try BoundDialer.wireName("edge.example")),
            resourceRecord(owner: try BoundDialer.wireName("edge.example"), type: 5,
                           data: try BoundDialer.wireName("portal.example"))
        ]
        let loopPacket = try dnsResponse(txid: txid, question: "portal.example", answers: loop)
        expectThrows("CNAME loop") {
            _ = try BoundDialer.dnsAnswers(loopPacket, txid: txid, name: "portal.example")
        }
    }

    private static func testDNSQueryFallback() throws {
        let txid: UInt16 = 0x2007
        let truncated = try dnsResponse(txid: txid, question: "portal.example", answers: [], flags: 0x8380)
        let answer = try dnsResponse(txid: txid, question: "portal.example",
                                     answers: [aRecord(owner: [0xc0, 0x0c], address: "192.0.2.8")])
        var transports = [Bool]()
        var requests = [[UInt8]]()
        let result = try BoundDialer.query("portal.example", txid: txid) { tcp, request in
            transports.append(tcp)
            requests.append(request)
            return tcp ? answer : truncated
        }
        expect(result == ["192.0.2.8"], "truncated UDP response retries over TCP")
        expect(transports == [false, true], "DNS fallback uses UDP followed by TCP")
        expect(requests.count == 2 && requests[0] == requests[1], "DNS retry reuses the identical request")

        var attempts = 0
        expectThrows("bad transaction ID does not retry") {
            _ = try BoundDialer.query("portal.example", txid: txid) { _, _ in
                attempts += 1
                return try dnsResponse(txid: txid &+ 1, question: "portal.example", answers: [])
            }
        }
        expect(attempts == 1, "wrong transaction ID stops without a fallback query")
    }

    private static func testResolveFiltering() throws {
        var queried = [(String, String)]()
        let resolved = try BoundDialer.resolve(
            "Portal.Example.", source: "192.0.2.53",
            servers: ["192.0.2.53", "198.18.0.2", "1.1.1.1", "1.1.1.1", "8.8.8.8"],
            query: { server, host in
                queried.append((server, host))
                return ["198.18.0.1", "192.0.2.53", "192.0.2.44"]
            })
        expect(resolved == ["192.0.2.44"], "resolver filters Fake-IP and the local source address")
        expect(queried.count == 1 && queried[0].0 == "1.1.1.1" && queried[0].1 == "portal.example",
               "resolver skips unsafe servers, deduplicates them, and normalizes aliases")

        var literalQueries = 0
        let literal = try BoundDialer.resolve("203.0.113.5", source: "192.0.2.53", servers: ["1.1.1.1"]) {
            _, _ in literalQueries += 1; return []
        }
        expect(literal == ["203.0.113.5"] && literalQueries == 0,
               "IPv4 literal resolves directly without a DNS query")

        var tried = [String]()
        expectThrows("resolver exhausts only four distinct servers") {
            _ = try BoundDialer.resolve("portal.example", source: "192.0.2.53",
                                        servers: ["1.1.1.1", "1.1.1.1", "8.8.8.8", "9.9.9.9", "4.2.2.2", "208.67.222.222"]) {
                server, _ in
                tried.append(server)
                throw POSIXError(.ETIMEDOUT)
            }
        }
        expect(tried.count == 4 && Set(tried).count == 4, "resolver caps work at four unique DNS servers")
    }

    private static func testRelayDomainForwarding() throws {
        let peer = PeerFD()
        let dialed = DialRequest()
        let relay = Relay(handshakeTimeout: 1, idleTimeout: 3) { host, port in
            dialed.record(host, port)
            let pair = try socketPair()
            peer.store(pair.1)
            return pair.0
        }
        defer { relay.close(); peer.close() }

        let port = try relay.start()
        let client = try connectLocal(port)
        defer { Darwin.close(client) }
        expect(try greeting(client) == [5, 0], "relay negotiates SOCKS5 no-auth")
        try sendAll(client, domainRequest("relay.example", port: 443))
        expect(try receiveReply(client) == [5, 0], "relay accepts a domain CONNECT")
        let request = dialed.value
        expect(request?.0 == "relay.example" && request?.1 == 443,
               "relay passes domain and port to injected dialer")

        let upstream = try peer.requireFD()
        let requestData = Array("client-to-upstream".utf8)
        try sendAll(client, requestData)
        expect(try receiveExactly(upstream, requestData.count) == requestData,
               "relay forwards client bytes to the injected upstream")
        let responseData = Array("upstream-to-client".utf8)
        try sendAll(upstream, responseData)
        expect(try receiveExactly(client, responseData.count) == responseData,
               "relay forwards upstream bytes to the SOCKS client")
        let stats = waitForStats(relay, connected: 1, failed: 0, bytes: responseData.count)
        expect(stats.0 == 1 && stats.1 == 0 && stats.2 >= responseData.count,
               "relay accumulates connected, failed, and downstream byte statistics")
    }

    private static func testRelayIPv4Forwarding() throws {
        let peer = PeerFD()
        let dialed = DialRequest()
        let relay = Relay(handshakeTimeout: 1, idleTimeout: 3) { host, port in
            dialed.record(host, port)
            let pair = try socketPair()
            peer.store(pair.1)
            return pair.0
        }
        defer { relay.close(); peer.close() }

        let client = try connectLocal(relay.start())
        defer { Darwin.close(client) }
        expect(try greeting(client) == [5, 0], "relay offers no-auth for IPv4 CONNECT")
        try sendAll(client, ipv4Request("203.0.113.9", port: 8443))
        expect(try receiveReply(client) == [5, 0], "relay accepts an IPv4 CONNECT")
        let request = dialed.value
        expect(request?.0 == "203.0.113.9" && request?.1 == 8443,
               "relay passes IPv4 target and port to dialer")
        relay.close()
        try expectEOF(client, "closing relay closes an active SOCKS client")
        relay.close()
    }

    private static func testRelayFailurePaths() throws {
        let dialCalls = Counter()
        let relay = Relay(handshakeTimeout: 1, idleTimeout: 2) { _, _ in
            dialCalls.increment()
            throw POSIXError(.ECONNREFUSED)
        }
        defer { relay.close() }
        let port = try relay.start()

        let noAuth = try connectLocal(port)
        try sendAll(noAuth, [5, 1, 2])
        expect(try receiveExactly(noAuth, 2) == [5, 255], "relay rejects clients without no-auth support")
        try expectEOF(noAuth, "relay closes after unsupported SOCKS authentication")
        Darwin.close(noAuth)
        expect(relay.stats().1 == 0, "unsupported authentication is not counted as a protocol failure")

        let refused = try connectLocal(port)
        expect(try greeting(refused) == [5, 0], "dial failure path completes method negotiation")
        try sendAll(refused, domainRequest("refused.example", port: 443))
        expect(try receiveReply(refused) == [5, 4], "dial failure returns SOCKS general failure")
        try expectEOF(refused, "dial failure closes the client")
        Darwin.close(refused)
        expect(dialCalls.value == 1, "dial failure invokes only the injected dialer")
        expect(waitForStats(relay, connected: 0, failed: 1, bytes: 0).1 == 1,
               "dial failure increments the failed statistic")

        let zeroPort = try connectLocal(port)
        expect(try greeting(zeroPort) == [5, 0], "zero-port path completes method negotiation")
        try sendAll(zeroPort, domainRequest("refused.example", port: 0))
        expect(try receiveReply(zeroPort) == [5, 4], "zero destination port is rejected")
        try expectEOF(zeroPort, "invalid request closes the client")
        Darwin.close(zeroPort)
        expect(dialCalls.value == 1, "invalid port never reaches the dialer")
        expect(relay.stats().1 == 2, "invalid request increments failed statistics")
    }

    private static func testRelayTimeoutAndClose() throws {
        let relay = Relay(handshakeTimeout: 0.15, idleTimeout: 1) { _, _ in
            throw POSIXError(.ECONNREFUSED)
        }
        let client = try connectLocal(relay.start())
        defer { Darwin.close(client); relay.close() }
        expect(try receiveReply(client) == [5, 4], "handshake timeout returns a failure reply")
        try expectEOF(client, "handshake timeout closes its client")
        expect(waitForStats(relay, connected: 0, failed: 1, bytes: 0).1 == 1,
               "handshake timeout increments failed statistics")
        relay.close()
        relay.close()
    }
}

private final class PeerFD {
    private let lock = NSLock()
    private var descriptor: Int32 = -1

    func store(_ fd: Int32) {
        lock.lock()
        descriptor = fd
        lock.unlock()
    }

    func requireFD() throws -> Int32 {
        lock.lock()
        defer { lock.unlock() }
        guard descriptor >= 0 else { throw POSIXError(.EBADF) }
        return descriptor
    }

    func close() {
        lock.lock()
        let fd = descriptor
        descriptor = -1
        lock.unlock()
        if fd >= 0 { Darwin.close(fd) }
    }
}

private final class DialRequest {
    private let lock = NSLock()
    private var host: String?
    private var destinationPort: UInt16 = 0

    func record(_ host: String, _ port: UInt16) {
        lock.lock()
        self.host = host
        destinationPort = port
        lock.unlock()
    }

    var value: (String, UInt16)? {
        lock.lock()
        defer { lock.unlock() }
        guard let host else { return nil }
        return (host, destinationPort)
    }
}

private final class Counter {
    private let lock = NSLock()
    private var count = 0

    func increment() {
        lock.lock()
        count += 1
        lock.unlock()
    }

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}
