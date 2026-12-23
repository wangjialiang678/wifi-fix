import Darwin
import Foundation

/// Per-run SOCKS5 CONNECT relay. Only dial() may open an upstream connection.
final class Relay {
    private let loop: RelayLoop

    convenience init(dial: @escaping (String, UInt16) throws -> Int32) {
        self.init(handshakeTimeout: 8, idleTimeout: 60, dial: dial)
    }

    init(handshakeTimeout: TimeInterval, idleTimeout: TimeInterval,
         dial: @escaping (String, UInt16) throws -> Int32) {
        loop = RelayLoop(handshake: handshakeTimeout, idle: idleTimeout, dial: dial)
    }

    func start() throws -> UInt16 { try loop.start() }
    func close() { loop.stop() }
    func stats() -> (Int, Int, Int) { loop.stats() }
    deinit { loop.stop() }
}

private final class RelayLoop {
    private enum Failure: Error { case unavailable, invalid, disconnected }
    private final class Session {
        enum Stage { case greeting, request, dialing, forwarding }
        let client: Int32
        var remote: Int32 = -1
        var stage = Stage.greeting
        var deadline: TimeInterval
        var upstream = Data()
        var downstream = Data()
        var clientEOF = false
        var remoteEOF = false

        init(_ fd: Int32, _ deadline: TimeInterval) {
            self.client = fd
            self.deadline = deadline
        }
    }

    private let dial: (String, UInt16) throws -> Int32
    private let handshake: TimeInterval
    private let idle: TimeInterval
    private let lock = NSLock()
    private let worker = DispatchGroup()
    private var stopping = false
    private var wake: [Int32] = [-1, -1]
    private var results: [(Session, Int32)] = []
    private var connected = 0, failed = 0, received = 0

    // Only the poll loop touches sessions and closes their descriptors. Dial
    // completions carry object identity, since a timed-out fd may be reused.
    private var sessions: [Int32: Session] = [:]
    private var expiredDials = 0
    private var scratch = [UInt8](repeating: 0, count: 65536)
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    init(handshake: TimeInterval, idle: TimeInterval,
         dial: @escaping (String, UInt16) throws -> Int32) {
        self.handshake = handshake
        self.idle = idle
        self.dial = dial
    }

    func stats() -> (Int, Int, Int) {
        lock.lock()
        defer { lock.unlock() }
        return (connected, failed, received)
    }

    private func prepare(_ fd: Int32) throws {
        var yes: Int32 = 1
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0,
              fcntl(fd, F_SETFD, FD_CLOEXEC) == 0,
              setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size)) == 0
        else { throw Failure.unavailable }
    }

    func start() throws -> UInt16 {
        lock.lock()
        defer { lock.unlock() }
        guard !stopping, wake[0] < 0 else { throw Failure.unavailable }
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        guard listener >= 0 else { throw Failure.unavailable }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
        var size = socklen_t(address.sin_len)
        do {
            try prepare(listener)
            try withUnsafeMutablePointer(to: &address) { ptr in
                try ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    guard Darwin.bind(listener, sa, size) == 0, listen(listener, 32) == 0,
                          getsockname(listener, sa, &size) == 0 else { throw Failure.unavailable }
                }
            }
            guard socketpair(AF_UNIX, SOCK_STREAM, 0, &wake) == 0 else { throw Failure.unavailable }
            try prepare(wake[0])
            try prepare(wake[1])
        } catch {
            Darwin.close(listener)
            for fd in wake where fd >= 0 { Darwin.close(fd) }
            wake = [-1, -1]
            throw error
        }
        worker.enter()
        DispatchQueue(label: "wifi-fix.relay").async { [self] in
            run(listener)
            worker.leave()
        }
        return UInt16(bigEndian: address.sin_port)
    }

    // Called under lock. A full wake socket already guarantees a readable event.
    private func notify() {
        guard wake[1] >= 0 else { return }
        var byte: UInt8 = 1
        while send(wake[1], &byte, 1, 0) < 0 && errno == EINTR {}
    }

    func stop() {
        lock.lock()
        stopping = true
        notify()
        lock.unlock()
        worker.wait()
    }

    private func acceptClients(_ listener: Int32) {
        for _ in 0..<32 {
            let fd = accept(listener, nil, nil)
            guard fd >= 0 else { return }
            guard sessions.count + expiredDials < 64, (try? prepare(fd)) != nil else {
                Darwin.close(fd)
                continue
            }
            sessions[fd] = Session(fd, now + handshake)
        }
    }

    private func disconnect(_ session: Session, rejected: Bool = false) {
        guard sessions[session.client] === session else { return }
        sessions.removeValue(forKey: session.client)
        if session.stage == .dialing { expiredDials += 1 }
        if rejected {
            lock.lock()
            failed += 1
            lock.unlock()
            try? reply(session.client, [5, 4, 0, 1, 0, 0, 0, 0, 0, 0])
        }
        Darwin.close(session.client)
        if session.remote >= 0 { Darwin.close(session.remote) }
    }

    private func beginDial(_ session: Session, _ host: String, _ port: UInt16) {
        session.stage = .dialing
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let fd = (try? dial(host, port)) ?? -1
            lock.lock()
            defer { lock.unlock() }
            if stopping {
                if fd >= 0 { Darwin.close(fd) }
            } else {
                results.append((session, fd))
                notify()
            }
        }
    }

    private func finishDial(_ session: Session, _ fd: Int32) {
        guard sessions[session.client] === session else {
            expiredDials -= 1
            if fd >= 0 { Darwin.close(fd) }
            return
        }
        session.stage = .request
        session.remote = fd
        guard fd >= 0, now < session.deadline, (try? prepare(fd)) != nil else {
            disconnect(session, rejected: true)
            return
        }
        session.stage = .forwarding
        session.deadline = now + idle
        lock.lock()
        connected += 1
        lock.unlock()
        do { try reply(session.client, [5, 0, 0, 1, 0, 0, 0, 0, 0, 0]) }
        catch { disconnect(session) }
    }

    private func reply(_ fd: Int32, _ bytes: [UInt8]) throws {
        try bytes.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let n = send(fd, raw.baseAddress!.advanced(by: offset), raw.count - offset, 0)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw Failure.disconnected }
                offset += n
            }
        }
    }

    private func negotiate(_ s: Session) throws {
        if s.stage == .greeting {
            guard s.upstream.count >= 2 else { return }
            let count = Int(s.upstream[s.upstream.startIndex + 1])
            guard s.upstream.count >= 2 + count else { return }
            guard s.upstream.first == 5, s.upstream.dropFirst(2).prefix(count).contains(0) else {
                try reply(s.client, [5, 255])
                disconnect(s)
                return
            }
            try reply(s.client, [5, 0])
            s.upstream.removeFirst(2 + count)
            s.stage = .request
        }
        let bytes = Array(s.upstream.prefix(262))
        guard bytes.count >= 4 else { return }
        guard bytes[0...2].elementsEqual([5, 1, 0]) else { throw Failure.invalid }
        let host: String
        let end: Int
        switch bytes[3] {
        case 1:
            guard bytes.count >= 10 else { return }
            host = bytes[4..<8].map(String.init).joined(separator: ".")
            end = 8
        case 3:
            guard bytes.count >= 5 else { return }
            end = 5 + Int(bytes[4])
            guard end > 5 else { throw Failure.invalid }
            guard bytes.count >= end + 2 else { return }
            let name = bytes[5..<end]
            guard name.allSatisfy({ (33...126).contains($0) }) else { throw Failure.invalid }
            host = String(decoding: name, as: UTF8.self)
        default: throw Failure.invalid
        }
        let port = UInt16(bytes[end]) << 8 | UInt16(bytes[end + 1])
        guard port != 0 else { throw Failure.invalid }
        // A client may have pipelined application bytes after its request.
        s.upstream.removeFirst(end + 2)
        beginDial(s, host, port)
    }

    private func readInto(_ fd: Int32, _ data: inout Data) throws -> Int {
        let capacity = scratch.count
        let count = recv(fd, &scratch, capacity, 0)
        if count > 0 { data.append(contentsOf: scratch.prefix(count)) }
        if count < 0 && errno != EAGAIN && errno != EINTR { throw Failure.disconnected }
        return count
    }

    private func flush(_ data: inout Data, _ fd: Int32) throws -> Bool {
        let n = data.withUnsafeBytes { send(fd, $0.baseAddress, $0.count, 0) }
        if n < 0 && (errno == EAGAIN || errno == EINTR) { return false }
        guard n > 0 else { throw Failure.disconnected }
        data.removeFirst(n)
        return true
    }

    private func handle(_ s: Session, _ client: Int16, _ remote: Int16) throws {
        if s.stage == .dialing { return }
        if s.stage != .forwarding {
            if client != 0 {
                guard try readInto(s.client, &s.upstream) != 0 else { throw Failure.disconnected }
                try negotiate(s)
            }
            return
        }
        var moved = false
        if client != 0 && !s.downstream.isEmpty {
            if try flush(&s.downstream, s.client) { moved = true }
        }
        if remote != 0 && !s.upstream.isEmpty {
            if try flush(&s.upstream, s.remote) { moved = true }
        }
        if client != 0 && !s.clientEOF && s.upstream.isEmpty {
            let n = try readInto(s.client, &s.upstream)
            if n == 0 { s.clientEOF = true; shutdown(s.remote, SHUT_WR) }
            if n > 0 { moved = true }
        }
        if remote != 0 && !s.remoteEOF && s.downstream.isEmpty {
            let n = try readInto(s.remote, &s.downstream)
            if n == 0 { s.remoteEOF = true; shutdown(s.client, SHUT_WR) }
            if n > 0 {
                lock.lock()
                received += n
                lock.unlock()
                moved = true
            }
        }
        if moved { s.deadline = now + idle }
        if s.clientEOF && s.remoteEOF { disconnect(s) }
    }

    private func watch(_ fd: Int32, read: Bool, write: Bool = false) -> pollfd {
        let events = (read ? Int16(POLLIN) : 0) | (write ? Int16(POLLOUT) : 0)
        return pollfd(fd: events == 0 ? -1 : fd, events: events, revents: 0)
    }

    private func run(_ listener: Int32) {
        defer {
            Darwin.close(listener)
            for s in Array(sessions.values) { disconnect(s) }
            lock.lock()
            stopping = true
            for (_, fd) in results where fd >= 0 { Darwin.close(fd) }
            results.removeAll()
            for fd in wake { Darwin.close(fd) }
            wake = [-1, -1]
            lock.unlock()
        }
        while true {
            var fds = [watch(wake[0], read: true), watch(listener, read: true)]
            let active = Array(sessions.values)
            var deadline = TimeInterval.infinity
            for s in active {
                deadline = min(deadline, s.deadline)
                let piping = s.stage == .forwarding
                let reading = piping ? !s.clientEOF && s.upstream.isEmpty : s.stage != .dialing
                fds.append(watch(s.client, read: reading, write: !s.downstream.isEmpty))
                fds.append(watch(s.remote, read: piping && !s.remoteEOF && s.downstream.isEmpty,
                                 write: piping && !s.upstream.isEmpty))
            }
            let ms: Int32 = active.isEmpty ? -1 : Int32(clamping: Int(ceil(max(0, deadline - now) * 1000)))
            let count = poll(&fds, nfds_t(fds.count), ms)
            if count < 0 && errno == EINTR { continue }
            guard count >= 0 else { return }
            if fds[0].revents != 0 {
                let capacity = scratch.count
                while recv(wake[0], &scratch, capacity, 0) > 0 {}
            }
            lock.lock()
            let done = results
            results.removeAll()
            let stop = stopping
            lock.unlock()
            if stop {
                for (_, fd) in done where fd >= 0 { Darwin.close(fd) }
                return
            }
            for (i, s) in active.enumerated() {
                do {
                    guard now < s.deadline else { throw Failure.disconnected }
                    try handle(s, fds[2 + i * 2].revents, fds[3 + i * 2].revents)
                } catch {
                    disconnect(s, rejected: s.stage != .forwarding)
                }
            }
            for (session, fd) in done { finishDial(session, fd) }
            if fds[1].revents != 0 { acceptClients(listener) }
        }
    }
}
