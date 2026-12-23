import Darwin
import Foundation

/// IPv4 only. Every socket, including DNS retries, uses the same interface and source.
final class BoundDialer: @unchecked Sendable {
    private enum Failure: Error {
        case invalid, unavailable, system(Int32)
    }

    private let index: UInt32
    private let source: String
    private let servers: [String]

    init(device: String, source: String, servers: [String]) throws {
        guard device.hasPrefix("en"), device.utf8.count > 2,
              device.utf8.dropFirst(2).allSatisfy({ (48...57).contains($0) }),
              Self.usableIP(source) else { throw Failure.invalid }
        index = if_nametoindex(device)
        guard index != 0 else { throw Failure.unavailable }
        self.source = source
        self.servers = servers
        for kind in [SOCK_DGRAM, SOCK_STREAM] {
            Darwin.close(try boundSocket(kind))
        }
    }

    private static func ipv4(_ address: String) -> in_addr? {
        guard (7...15).contains(address.utf8.count), !address.utf8.contains(0) else { return nil }
        var ip = in_addr()
        guard inet_pton(AF_INET, address, &ip) == 1 else { return nil }
        // Some implementations accept leading zeros. Require one canonical spelling.
        let parts = address.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4, parts.allSatisfy({ $0.count == 1 || $0.first != "0" }) else { return nil }
        return ip
    }

    private static func isFake(_ ip: String) -> Bool {
        ip.hasPrefix("198.18.") || ip.hasPrefix("198.19.")
    }

    static func usableIP(_ address: String) -> Bool {
        guard let ip = ipv4(address) else { return false }
        let value = UInt32(bigEndian: ip.s_addr)
        let first = value >> 24
        return first > 0 && first < 224 && first != 127 && value >> 16 != 0xa9fe && !isFake(address)
    }

    static func normalizeHost(_ host: String) throws -> String {
        var name = host
        if name.hasSuffix(".") { name.removeLast() }
        guard (1...253).contains(name.utf8.count), name.utf8.allSatisfy({
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0)
                || $0 == 45 || $0 == 46 || $0 == 95
        }) else { throw Failure.invalid }
        for label in name.split(separator: ".", omittingEmptySubsequences: false) {
            guard (1...63).contains(label.utf8.count), label.first != "-", label.last != "-" else {
                throw Failure.invalid
            }
        }
        return name.lowercased()
    }

    static func wireName(_ host: String) throws -> [UInt8] {
        var bytes = [UInt8]()
        for label in try normalizeHost(host).split(separator: ".") {
            bytes.append(UInt8(label.utf8.count))
            bytes.append(contentsOf: label.utf8)
        }
        return bytes + [0]
    }

    private struct Packet {
        let bytes: [UInt8]

        func word(_ offset: Int) throws -> UInt16 {
            guard offset + 2 <= bytes.count else { throw Failure.invalid }
            return UInt16(bytes[offset]) << 8 | UInt16(bytes[offset + 1])
        }

        // Preserve the offset after the first pointer. Bound both traversal and expanded size.
        func name(_ offset: inout Int) throws -> String {
            var cursor = offset
            var next: Int?
            var result = [UInt8]()
            for _ in 0..<128 {
                guard cursor < bytes.count else { throw Failure.invalid }
                let size = Int(bytes[cursor])
                if size == 0 {
                    offset = next ?? cursor + 1
                    return String(decoding: result, as: UTF8.self)
                }
                if size >= 192 {
                    let target = Int(try word(cursor) & 0x3fff)
                    guard target >= 12, target < cursor else { throw Failure.invalid }
                    if next == nil { next = cursor + 2 }
                    cursor = target
                    continue
                }
                cursor += 1
                guard size <= 63, cursor + size <= bytes.count else { throw Failure.invalid }
                if !result.isEmpty { result.append(46) }
                for byte in bytes[cursor..<(cursor + size)] {
                    // An embedded dot must never compare equal to two separate labels.
                    guard byte < 128, byte != 46, byte != 0 else { throw Failure.invalid }
                    result.append((65...90).contains(byte) ? byte + 32 : byte)
                }
                guard result.count <= 253 else { throw Failure.invalid }
                cursor += size
            }
            throw Failure.invalid
        }

        func header(txid: UInt16, allowTruncated: Bool) throws -> UInt16 {
            let flags = try word(2)
            guard (12...65535).contains(bytes.count), try word(0) == txid,
                  flags & 0xf84f == 0x8000, allowTruncated || flags & 0x0200 == 0,
                  try word(4) == 1 else { throw Failure.invalid }
            return flags
        }

        func afterQuestion(_ expected: String) throws -> Int {
            var offset = 12
            guard try name(&offset) == expected, try word(offset) == 1,
                  try word(offset + 2) == 1 else { throw Failure.invalid }
            return offset + 4
        }
    }

    static func dnsAnswers(_ packet: [UInt8], txid: UInt16, name: String) throws -> [String] {
        let message = Packet(bytes: packet)
        _ = try message.header(txid: txid, allowTruncated: false)
        var question = try normalizeHost(name)
        var position = try message.afterQuestion(question)
        var aliases = [String: String]()
        var addresses = [String: [String]]()
        let count = Int(try message.word(6))
        guard count <= (packet.count - position) / 11 else { throw Failure.invalid }
        for _ in 0..<count {
            let owner = try message.name(&position)
            let type = try message.word(position)
            let family = try message.word(position + 2)
            let length = Int(try message.word(position + 8))
            position += 10
            let end = position + length
            guard end <= packet.count else { throw Failure.invalid }
            if family == 1 && type == 1 && length == 4 {
                let ip = packet[position..<end].map(String.init).joined(separator: ".")
                addresses[owner, default: []].append(ip)
            } else if family == 1 && type == 5 {
                let alias = try message.name(&position)
                guard position == end, !alias.isEmpty, aliases[owner] == nil || aliases[owner] == alias else {
                    throw Failure.invalid
                }
                aliases[owner] = alias
            }
            position = end
        }
        var visited = Set<String>()
        while let alias = aliases[question] {
            guard visited.insert(question).inserted, visited.count <= 16 else { throw Failure.invalid }
            question = alias
        }
        var seen = Set<String>()
        return (addresses[question] ?? []).filter { seen.insert($0).inserted }
    }

    static func query(_ host: String, txid: UInt16,
                      exchange: (_ tcp: Bool, _ request: [UInt8]) throws -> [UInt8]) throws -> [String] {
        var request: [UInt8] = [UInt8(txid >> 8), UInt8(truncatingIfNeeded: txid), 1, 0, 0, 1, 0, 0, 0, 0, 0, 0]
        request += try wireName(host)
        request += [0, 1, 0, 1]
        var bytes = try exchange(false, request)
        let udp = Packet(bytes: bytes)
        let flags = try udp.header(txid: txid, allowTruncated: true)
        if flags & 0x0200 != 0 {
            // A header-only truncation has no question to compare. Reject a
            // mismatched question before opening a second connection.
            if bytes.count > 12 { _ = try udp.afterQuestion(normalizeHost(host)) }
            bytes = try exchange(true, request)
        }
        return try dnsAnswers(bytes, txid: txid, name: host)
    }

    private static func endpoint(_ address: String, port: UInt16,
                                 _ action: (UnsafePointer<sockaddr>, socklen_t) -> Int32) throws -> Int32 {
        guard let ip = ipv4(address) else { throw Failure.invalid }
        var target = sockaddr_in()
        target.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        target.sin_family = sa_family_t(AF_INET)
        target.sin_port = port.bigEndian
        target.sin_addr = ip
        return withUnsafePointer(to: &target) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                action($0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
    }

    /// Caller owns the returned descriptor. No unbound path on any failure.
    func boundSocket(_ kind: Int32) throws -> Int32 {
        guard kind == SOCK_STREAM || kind == SOCK_DGRAM else { throw Failure.invalid }
        let fd = socket(AF_INET, kind, 0)
        guard fd >= 0 else { throw Failure.system(errno) }
        do {
            var requested = index
            var actual: UInt32 = 0
            var enabled: Int32 = 1
            let size = socklen_t(MemoryLayout<UInt32>.size)
            var length = size
            guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0,
                  fcntl(fd, F_SETFL, O_NONBLOCK) == 0,
                  setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &enabled, size) == 0,
                  setsockopt(fd, IPPROTO_IP, IP_BOUND_IF, &requested, size) == 0,
                  getsockopt(fd, IPPROTO_IP, IP_BOUND_IF, &actual, &length) == 0,
                  length == size, actual == index else { throw Failure.unavailable }
            let result = try Self.endpoint(source, port: 0) { Darwin.bind(fd, $0, $1) }
            guard result == 0 else { throw Failure.system(errno) }
            var local = sockaddr_in()
            length = socklen_t(MemoryLayout<sockaddr_in>.size)
            let status = withUnsafeMutablePointer(to: &local) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
            }
            guard status == 0, local.sin_family == AF_INET,
                  local.sin_addr.s_addr == Self.ipv4(source)?.s_addr else { throw Failure.unavailable }
            return fd
        } catch {
            Darwin.close(fd)
            throw error
        }
    }

    private static func wait(_ fd: Int32, _ events: Int32, until limit: DispatchTime) throws {
        var item = pollfd(fd: fd, events: Int16(events), revents: 0)
        while true {
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < limit.uptimeNanoseconds else { throw Failure.system(ETIMEDOUT) }
            let millis = Int32((limit.uptimeNanoseconds - now + 999_999) / 1_000_000)
            let n = poll(&item, 1, millis)
            if n > 0 { return } // Read SO_ERROR or recv/send for the actual socket error.
            if n == 0 { throw Failure.system(ETIMEDOUT) }
            if errno != EINTR { throw Failure.system(errno) }
        }
    }

    private func open(_ ip: String, port: UInt16, kind: Int32, until limit: DispatchTime) throws -> Int32 {
        guard Self.usableIP(ip), ip != source, port != 0 else { throw Failure.invalid }
        let fd = try boundSocket(kind)
        do {
            let result = try Self.endpoint(ip, port: port) { Darwin.connect(fd, $0, $1) }
            if result != 0 {
                guard errno == EINPROGRESS || errno == EINTR else { throw Failure.system(errno) }
                try Self.wait(fd, POLLOUT, until: limit)
                var error: Int32 = 0
                var size = socklen_t(MemoryLayout<Int32>.size)
                guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &size) == 0 else { throw Failure.system(errno) }
                guard error == 0 else { throw Failure.system(error) }
            }
            return fd
        } catch {
            Darwin.close(fd)
            throw error
        }
    }

    // A single deadline covers UDP, a possible TCP reconnect, and all partial I/O.
    private func exchange(_ server: String, tcp: Bool, request: [UInt8], until limit: DispatchTime) throws -> [UInt8] {
        let fd = try open(server, port: 53, kind: tcp ? SOCK_STREAM : SOCK_DGRAM, until: limit)
        defer { Darwin.close(fd) }
        let bytes = tcp ? [UInt8(request.count >> 8), UInt8(truncatingIfNeeded: request.count)] + request : request
        try bytes.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                try Self.wait(fd, POLLOUT, until: limit)
                let n = send(fd, raw.baseAddress!.advanced(by: offset), raw.count - offset, 0)
                if n < 0 && (errno == EINTR || errno == EAGAIN) { continue }
                guard n > 0, tcp || n == raw.count else { throw Failure.system(errno) }
                offset += n
            }
        }
        func receive(_ count: Int) throws -> [UInt8] {
            var buffer = [UInt8](repeating: 0, count: count)
            let length = try buffer.withUnsafeMutableBytes { raw -> Int in
                var offset = 0
                while offset < count {
                    try Self.wait(fd, POLLIN, until: limit)
                    let n = recv(fd, raw.baseAddress!.advanced(by: offset), count - offset, 0)
                    if n < 0 && (errno == EINTR || errno == EAGAIN) { continue }
                    guard n > 0 else { throw Failure.system(n == 0 ? ECONNRESET : errno) }
                    offset += n
                    if !tcp { break }
                }
                return offset
            }
            return Array(buffer.prefix(length))
        }
        if !tcp { return try receive(65535) }
        let header = try receive(2)
        let size = Int(header[0]) << 8 | Int(header[1])
        guard size >= 12 else { throw Failure.invalid }
        return try receive(size)
    }

    private struct Snapshot {
        var server = "none"
        var answers = "none"
        var usable = "none"
        var errors = [String]()
        var fake = [String]()

        static func show(_ ips: [String]) -> String {
            if ips.isEmpty { return "none" }
            return ips.prefix(4).joined(separator: ",") + (ips.count > 4 ? "+\(ips.count - 4)" : "")
        }

        func line(_ host: String) -> String {
            let failures = errors.isEmpty ? "none" : errors.prefix(3).joined(separator: ",")
            let hits = fake.isEmpty ? "" : " fake=\(Self.show(fake))"
            return "DNS host=\(host) server=\(server) answers=\(answers) usable=\(usable) errors=\(failures)\(hits)"
        }
    }

    private static func reason(_ error: Error, prefix: String) -> String {
        guard case Failure.system(let code) = error else { return prefix + "-error" }
        switch code {
        case ETIMEDOUT: return prefix + "-timeout"
        case ECONNRESET: return prefix + "-reset"
        case ECONNREFUSED: return prefix + "-refused"
        case ENETUNREACH, EHOSTUNREACH: return prefix + "-no-route"
        case ENETDOWN: return prefix + "-network-down"
        default: return prefix + "-error-\(code)"
        }
    }

    static func resolve(_ host: String, source: String, servers: [String],
                        query: (String, String) throws -> [String]) throws -> [String] {
        var snapshot = Snapshot()
        return try lookup(normalizeHost(host), source: source, servers: servers, snapshot: &snapshot, query: query)
    }

    private static func lookup(_ host: String, source: String, servers: [String], snapshot: inout Snapshot,
                               query: (String, String) throws -> [String]) throws -> [String] {
        if host.utf8.allSatisfy({ $0 == 46 || (48...57).contains($0) }) {
            snapshot.server = "literal"
            snapshot.answers = host
            if isFake(host), ipv4(host) != nil { snapshot.fake = [host] }
            guard usableIP(host), host != source else { throw Failure.invalid }
            snapshot.usable = host
            return [host]
        }
        var attempted = Set<String>()
        for server in servers {
            if attempted.count == 4 { break }
            guard usableIP(server), server != source, attempted.insert(server).inserted else { continue }
            do {
                let answers = try query(server, host)
                let valid = answers.filter { usableIP($0) && $0 != source }
                for ip in answers where snapshot.fake.count < 4 && isFake(ip) && !snapshot.fake.contains(ip) {
                    snapshot.fake.append(ip)
                }
                snapshot.server = server
                snapshot.answers = Snapshot.show(answers)
                snapshot.usable = Snapshot.show(valid)
                if !valid.isEmpty { return valid }
            } catch {
                snapshot.errors.append(server + ":" + reason(error, prefix: "dns"))
            }
        }
        throw Failure.unavailable
    }

    // Keep only completed lookups. The lock never spans network I/O.
    private struct Event: Hashable {
        let host: String
        let port: UInt16
        let detail: String
        let success: Bool

        func line(_ count: Int) -> String {
            if success { return "DIRECT_OK host=\(host) ip=\(detail) port=\(port) count=\(count)" }
            return "DIRECT_FAIL host=\(host) port=\(port) reason=\(detail) count=\(count)"
        }
    }

    private let lock = NSLock()
    private var snapshots = [String: Snapshot]()
    private var events = [Event: Int]()

    private func record(_ host: String, port: UInt16, detail: String, success: Bool, snapshot: Snapshot) {
        lock.lock()
        defer { lock.unlock() }
        let event = Event(host: host, port: port, detail: detail, success: success)
        if events[event] == nil && events.count >= 128, let leastFrequent = events.min(by: { $0.value < $1.value }) {
            events.removeValue(forKey: leastFrequent.key)
        }
        events[event, default: 0] += 1
        if snapshots[host] == nil && snapshots.count >= 128, let key = snapshots.keys.first {
            snapshots.removeValue(forKey: key)
        }
        var combined = snapshot
        for ip in snapshots[host]?.fake ?? [] where combined.fake.count < 4 && !combined.fake.contains(ip) {
            combined.fake.append(ip)
        }
        snapshots[host] = combined
    }

    func diagnostics(priority: String?) -> [String] {
        let preferred = priority.flatMap { try? Self.normalizeHost($0) }
        lock.lock()
        let counts = events
        let dns = snapshots
        lock.unlock()
        let ordered = counts.sorted { a, b in
            if (a.key.host == preferred) != (b.key.host == preferred) { return a.key.host == preferred }
            if a.value != b.value { return a.value > b.value }
            return (a.key.host, a.key.port, a.key.detail) < (b.key.host, b.key.port, b.key.detail)
        }
        let selected = Array(ordered.filter { !$0.key.success }.prefix(6))
            + Array(ordered.filter { $0.key.success }.prefix(3))
        var lines = selected.map { $0.key.line($0.value) }
        var hosts = [String]()
        if let preferred, dns[preferred] != nil { hosts.append(preferred) }
        for entry in selected where !hosts.contains(entry.key.host) { hosts.append(entry.key.host) }
        for host in hosts.prefix(4) {
            if let snapshot = dns[host] { lines.append(snapshot.line(host)) }
        }
        return lines
    }

    /// On success ownership of a blocking TCP descriptor passes to the relay.
    func connect(host: String, port: UInt16) throws -> Int32 {
        let host = try Self.normalizeHost(host)
        guard port != 0 else { throw Failure.invalid }
        let deadline = DispatchTime.now() + .seconds(6)
        var snapshot = Snapshot()
        let addresses: [String]
        do {
            addresses = try Self.lookup(host, source: source, servers: servers, snapshot: &snapshot) { server, name in
                let limit = min(deadline, .now() + .milliseconds(1150))
                return try Self.query(name, txid: UInt16.random(in: .min ... .max)) { tcp, request in
                    try self.exchange(server, tcp: tcp, request: request, until: limit)
                }
            }
        } catch {
            record(host, port: port, detail: Self.reason(error, prefix: "dns"), success: false, snapshot: snapshot)
            throw error
        }
        for ip in addresses {
            do {
                guard DispatchTime.now() < deadline else { throw Failure.system(ETIMEDOUT) }
                let limit = min(deadline, .now() + .milliseconds(2500))
                let fd = try open(ip, port: port, kind: SOCK_STREAM, until: limit)
                guard fcntl(fd, F_SETFL, 0) == 0 else {
                    let code = errno
                    Darwin.close(fd)
                    throw Failure.system(code)
                }
                record(host, port: port, detail: ip, success: true, snapshot: snapshot)
                return fd
            } catch {
                record(host, port: port, detail: Self.reason(error, prefix: "connect"), success: false, snapshot: snapshot)
                if DispatchTime.now() >= deadline { break }
            }
        }
        throw Failure.unavailable
    }
}
