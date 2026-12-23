"""Per-run IPv4 transport for wifi-fix. No system resolver, proxy or TLS termination."""

import asyncio
import contextlib
import errno
import ipaddress
import json
import os
import re
import secrets
import signal
import socket
import struct
import sys
import tempfile
import time
from urllib.parse import urlsplit

FAKE = ipaddress.IPv4Network("198.18.0.0/15")
# Darwin <netinet/in.h>. Some macOS Python builds omit the symbolic constant.
IP_BOUND_IF = getattr(socket, "IP_BOUND_IF", 25)


def usable_ip(address):
    try:
        ip = ipaddress.IPv4Address(address)
    except ValueError:
        return False
    return (ip not in FAKE and not ip.is_loopback and not ip.is_link_local
            and 0 < ip.packed[0] < 224)


def bound_socket(device, source, kind):
    if not re.fullmatch(r"en[0-9]+", device) or not usable_ip(source):
        raise OSError("invalid Wi-Fi interface or address")
    index = socket.if_nametoindex(device)
    sock = socket.socket(socket.AF_INET, kind)
    try:
        sock.setsockopt(socket.IPPROTO_IP, IP_BOUND_IF, index)
        if sock.getsockopt(socket.IPPROTO_IP, IP_BOUND_IF) != index:
            raise OSError("interface binding not applied")
        sock.bind((source, 0))
        sock.setblocking(False)
        return sock
    except BaseException:
        sock.close()
        raise


def wire_name(host):
    labels = host.rstrip(".").encode("idna").lower().split(b".")
    if (sum(len(s) + 1 for s in labels) > 254
            or any(not re.fullmatch(rb"[a-z0-9_-]{1,63}", s) for s in labels)):
        raise ValueError("invalid DNS name")
    return b"".join(bytes([len(s)]) + s for s in labels) + b"\0"


def read_name(packet, pos):
    """Return a canonical label tuple and the offset after the encoded name."""
    labels, seen, end = [], set(), None
    while pos < len(packet) and pos not in seen and len(seen) < 128:
        seen.add(pos)
        size = packet[pos]
        pos += 1
        if size == 0:
            return tuple(labels), end or pos
        if size >= 192 and pos < len(packet):
            end = end or pos + 1
            pos = (size & 63) * 256 + packet[pos]
        elif size <= 63 and pos + size <= len(packet):
            labels.append(packet[pos:pos + size].lower())
            pos += size
        else:
            break
    raise ValueError("invalid DNS name or compression loop")


def dns_answers(packet, txid, name):
    if len(packet) < 12:
        raise ValueError("short header")
    ident, flags, qd, count, _, _ = struct.unpack_from("!6H", packet)
    if ident != txid or flags & 0xFA0F != 0x8000 or qd != 1:
        raise ValueError("invalid or truncated DNS response")
    question, pos = read_name(packet, 12)
    if (question != read_name(wire_name(name), 0)[0]
            or packet[pos:pos + 4] != b"\0\1\0\1"):
        raise ValueError("question mismatch")
    pos += 4
    records, aliases = [], {}
    for _ in range(count):
        owner, pos = read_name(packet, pos)
        if pos + 10 > len(packet):
            raise ValueError("short record")
        kind, family, _, length = struct.unpack_from("!HHIH", packet, pos)
        pos += 10
        end = pos + length
        if end > len(packet):
            raise ValueError("short data")
        if family == 1 and kind == 1 and length == 4:
            # Keep raw A records for diagnostics; resolve() filters unusable ones.
            records.append((owner, socket.inet_ntoa(packet[pos:end])))
        elif family == 1 and kind == 5:
            aliases[owner], next_pos = read_name(packet, pos)
            if next_pos != end:
                raise ValueError("bad alias")
        pos = end
    for _ in range(16):
        if question not in aliases:
            return list(dict.fromkeys(ip for owner, ip in records if owner == question))
        question = aliases[question]
    raise ValueError("CNAME loop")


async def close_stream(writer):
    writer.close()
    with contextlib.suppress(OSError, asyncio.TimeoutError):
        await asyncio.wait_for(writer.wait_closed(), 1)


def normalize_host(host):
    host = host.rstrip(".").lower()
    if (len(host) > 253 or not host
            or not re.fullmatch(r"[a-z0-9_](?:[a-z0-9_.-]*[a-z0-9_])?", host)):
        raise ValueError("invalid host")
    return host


def error_reason(exc, prefix="connect"):
    if isinstance(exc, asyncio.TimeoutError):
        return prefix + "-timeout"
    number = getattr(exc, "errno", None)
    names = {
        errno.ECONNRESET: "reset", errno.ETIMEDOUT: "timeout",
        errno.ECONNREFUSED: "refused", errno.ENETUNREACH: "no-route",
        errno.ENETDOWN: "network-down",
    }
    if number in names:
        return prefix + "-" + names[number]
    return prefix + "-error" + (("-" + str(number)) if number else "")


class BoundDialer:
    def __init__(self, device, source, servers):
        self.device, self.source = device, source
        self.servers = list(dict.fromkeys(s for s in servers if usable_ip(s) and s != source))[:4]
        self.failures = {}
        self.successes = {}
        self.dns = {}
        self.dns_errors = {}
        self.fake_ip_hits = {}

    async def connect(self, ip, port):
        # Only canonical IPv4 literals ever reach sock_connect.
        if not usable_ip(ip) or ip == self.source:
            raise OSError("invalid endpoint")
        sock = bound_socket(self.device, self.source, socket.SOCK_STREAM)
        try:
            await asyncio.get_running_loop().sock_connect(sock, (ip, port))
            return await asyncio.open_connection(sock=sock)
        except BaseException:
            sock.close()
            raise

    async def query(self, server, host):
        txid = secrets.randbits(16)
        req = struct.pack("!6H", txid, 0x100, 1, 0, 0, 0) + wire_name(host) + b"\0\1\0\1"
        loop = asyncio.get_running_loop()
        # A connected UDP socket accepts replies only from this resolver.
        with bound_socket(self.device, self.source, socket.SOCK_DGRAM) as sock:
            await loop.sock_connect(sock, (server, 53))
            await loop.sock_sendall(sock, req)
            data = await loop.sock_recv(sock, 65535)
        if len(data) >= 12 and data[:2] == req[:2] and data[2] & 2:
            reader, writer = await self.connect(server, 53)
            try:
                writer.write(struct.pack("!H", len(req)) + req)
                await writer.drain()
                length, = struct.unpack("!H", await reader.readexactly(2))
                data = await reader.readexactly(length)
            finally:
                await close_stream(writer)
        return dns_answers(data, txid, host)

    async def resolve(self, host):
        host = normalize_host(host)
        if re.fullmatch(r"[0-9.]+", host):
            self.dns[host] = ("literal", [host] if usable_ip(host) and host != self.source else [], [host])
            if not usable_ip(host) or host == self.source:
                raise OSError("invalid literal")
            return [host]
        last_snapshot = ("none", [], [])
        for server in self.servers:
            try:
                answers = await asyncio.wait_for(self.query(server, host), 1.15)
            except (ValueError, OSError, EOFError, asyncio.TimeoutError) as exc:
                self.dns_errors[(host, server)] = error_reason(exc, "dns")
                continue
            addresses = [ip for ip in answers if usable_ip(ip) and ip != self.source]
            fake_hits = [ip for ip in answers if ipaddress.IPv4Address(ip) in FAKE]
            if fake_hits:
                previous = self.fake_ip_hits.get(host, [])
                self.fake_ip_hits[host] = list(dict.fromkeys(previous + fake_hits))[:4]
            last_snapshot = (server, addresses, answers)
            self.dns[host] = last_snapshot
            if addresses:
                return addresses
        self.dns[host] = last_snapshot
        raise OSError("no usable Wi-Fi DNS answer")

    async def __call__(self, host, port):
        host = normalize_host(host)
        try:
            addresses = await self.resolve(host)
        except (OSError, ValueError) as exc:
            key = (host, port, error_reason(exc, "dns"))
            self.failures[key] = self.failures.get(key, 0) + 1
            raise
        for ip in addresses:
            try:
                pair = await asyncio.wait_for(self.connect(ip, port), 2.5)
                key = (host, ip, port)
                self.successes[key] = self.successes.get(key, 0) + 1
                return pair
            except (OSError, asyncio.TimeoutError) as exc:
                key = (host, port, error_reason(exc))
                self.failures[key] = self.failures.get(key, 0) + 1
        raise OSError("Wi-Fi connection failed")

    def diagnostic_lines(self, priority_host=None, limit=6):
        def ordered(items):
            return sorted(items, key=lambda item: (item[0][0] != priority_host, -item[1], item[0]))

        def show_ips(values):
            suffix = f"+{len(values) - 4}" if len(values) > 4 else ""
            return ",".join(values[:4]) + suffix if values else "none"

        lines = []
        failures = ordered(self.failures.items())[:limit]
        successes = ordered(self.successes.items())[:3]
        for (host, port, reason), count in failures:
            lines.append(f"DIRECT_FAIL host={host} port={port} reason={reason} count={count}")
        for (host, ip, port), count in successes:
            lines.append(f"DIRECT_OK host={host} ip={ip} port={port} count={count}")
        hosts = list(dict.fromkeys([key[0] for key, _ in failures + successes]))
        if priority_host in self.dns or priority_host in self.fake_ip_hits:
            hosts = [priority_host] + [host for host in hosts if host != priority_host]
        for host in hosts[:4]:
            server, addresses, raw = self.dns.get(host, ("none", [], []))
            errors = [f"{error_server}:{reason}" for (error_host, error_server), reason
                      in self.dns_errors.items() if error_host == host]
            fake = f" fake={show_ips(self.fake_ip_hits[host])}" if host in self.fake_ip_hits else ""
            lines.append(f"DNS host={host} server={server} answers={show_ips(raw)} usable={show_ips(addresses)} errors={','.join(errors[:3]) or 'none'}{fake}")
        return lines


class Relay:
    """SOCKS5 CONNECT only. Browser and curl own the full HTTP/TLS session."""
    def __init__(self, dial, handshake_timeout=6, idle_timeout=60):
        self.dial = dial
        self.handshake_timeout, self.idle_timeout = handshake_timeout, idle_timeout
        self.tasks = set()
        self.closing = False
        self.connected = self.failed = self.received = 0

    async def start(self):
        self.server = await asyncio.start_server(self.accept, "127.0.0.1", 0, backlog=32)
        return self.server.sockets[0].getsockname()[1]

    def accept(self, reader, writer):
        if self.closing or len(self.tasks) >= 64:
            writer.close()
            return
        task = asyncio.create_task(self.session(reader, writer))
        self.tasks.add(task)
        task.add_done_callback(self.tasks.discard)

    async def close(self):
        self.closing = True
        self.server.close()
        for task in list(self.tasks):
            task.cancel()
        await asyncio.gather(*self.tasks, return_exceptions=True)
        await self.server.wait_closed()

    async def handshake(self, reader, writer):
        try:
            version, n = await reader.readexactly(2)
            if version != 5 or 0 not in await reader.readexactly(n):
                writer.write(b"\5\xff")
                return None
            writer.write(b"\5\0")
            await writer.drain()
        except (EOFError, asyncio.CancelledError):
            writer.close()
            raise
        version, op, reserved, kind = await reader.readexactly(4)
        if (version, op, reserved) != (5, 1, 0):
            raise ValueError("only CONNECT supported")
        if kind == 1:
            host = socket.inet_ntoa(await reader.readexactly(4))
        elif kind == 3:
            length, = await reader.readexactly(1)
            host = (await reader.readexactly(length)).decode("ascii")
        else:
            raise ValueError("unsupported address family")
        port, = struct.unpack("!H", await reader.readexactly(2))
        if not port or not host:
            raise ValueError("empty host or port")
        return await self.dial(host, port)

    async def session(self, reader, writer):
        upstream = None
        try:
            pair = await asyncio.wait_for(self.handshake(reader, writer), self.handshake_timeout)
            if pair is None:
                return
            remote, upstream = pair
            self.connected += 1
            writer.write(b"\5\0\0\1" + bytes(6))
            await writer.drain()
            await self.forward(reader, writer, remote, upstream)
        except (asyncio.TimeoutError, ValueError, EOFError, OSError):
            if upstream is None:
                self.failed += 1
                if not writer.is_closing():
                    with contextlib.suppress(OSError):
                        writer.write(b"\5\4\0\1" + bytes(6))
        finally:
            writer.close()
            if upstream is not None:
                await close_stream(upstream)
            await close_stream(writer)

    async def forward(self, reader, writer, remote, upstream):
        last = time.monotonic()

        async def pump(src, dst):
            nonlocal last
            while True:
                chunk = await src.read(65536)
                if not chunk:
                    if dst.can_write_eof():
                        dst.write_eof()
                    return
                if src is remote:
                    self.received += len(chunk)
                last = time.monotonic()
                dst.write(chunk)
                await dst.drain()

        pumps = {asyncio.create_task(pump(reader, upstream)),
                 asyncio.create_task(pump(remote, writer))}
        try:
            pending = pumps
            while pending:
                remaining = last + self.idle_timeout - time.monotonic()
                if remaining <= 0:
                    break
                done, pending = await asyncio.wait(pending, timeout=remaining,
                                                   return_when=asyncio.FIRST_COMPLETED)
                for task in done:
                    task.result()
        finally:
            for task in pumps:
                task.cancel()
            await asyncio.gather(*pumps, return_exceptions=True)


def browser_args(browser, profile, port):
    return [
        browser, f"--user-data-dir={profile}",
        f"--proxy-server=socks5://127.0.0.1:{port}",
        "--proxy-bypass-list=<-loopback>",
        "--host-resolver-rules=MAP * ~NOTFOUND, EXCLUDE 127.0.0.1",
        "--disable-quic", "--force-webrtc-ip-handling-policy=disable_non_proxied_udp",
        "--no-first-run", "--no-default-browser-check", "--disable-background-networking",
        "--disable-component-update", "--disable-sync", "--disable-extensions",
        "--disable-default-apps", "--remote-debugging-pipe", "--app=about:blank",
    ]


class Navigation:
    """Track one main-document request with compact, query-free diagnostics."""
    def __init__(self):
        self.state = "unconfirmed"
        self.document = None
        self.main_frame_id = None
        self.request_id = None
        self.reason = ""
        self.host = ""
        self.http_status = 0

    @staticmethod
    def error_name(text):
        match = re.search(r"ERR_[A-Z0-9_]+", text or "")
        return match.group(0) if match else "navigation-error"

    @staticmethod
    def url_host(url):
        try:
            return urlsplit(url).hostname or ""
        except ValueError:
            return ""

    def start(self, frame_id, url):
        self.main_frame_id = frame_id
        self.host = self.url_host(url)

    @staticmethod
    def reason_rank(reason):
        if reason == "ERR_ABORTED":
            return 1
        if reason.startswith("ERR_"):
            return 3
        return 2 if reason else 0

    def set_reason(self, reason):
        if self.reason_rank(reason) >= self.reason_rank(self.reason):
            self.reason = reason

    def fail(self, reason, url=""):
        self.state = "failed"
        self.document = None
        self.set_reason(reason)
        host = self.url_host(url)
        if host:
            self.host = host

    def navigate_result(self, result):
        if result.get("isDownload"):
            self.fail("download")
            return "failed"
        if not result.get("errorText"):
            return None
        reason = self.error_name(result["errorText"])
        if reason == "ERR_ABORTED":
            self.set_reason(reason)
            return None
        self.fail(reason)
        return "failed"

    def main_document(self, params):
        return params.get("type") == "Document" and params.get("frameId") == self.main_frame_id

    def observe(self, event):
        method, params = event.get("method"), event.get("params", {})
        if method == "Network.requestWillBeSent" and self.main_document(params):
            self.request_id = params.get("requestId")
            self.host = self.url_host(params.get("documentURL", "")) or self.host
            self.http_status = 0
            self.document = None
            self.state = "unconfirmed"
            self.reason = ""
        elif (method == "Network.responseReceived" and self.main_document(params)
              and params.get("requestId") == self.request_id):
            response = params.get("response", {})
            self.http_status = int(response.get("status", 0))
            self.host = self.url_host(response.get("url", "")) or self.host
        elif (method == "Network.loadingFailed"
              and self.request_id is not None and params.get("requestId") == self.request_id):
            reason = self.error_name(params.get("errorText", ""))
            if reason == "ERR_ABORTED":
                self.set_reason(reason)
            else:
                self.fail(reason)
        elif method == "Page.frameNavigated":
            frame = params["frame"]
            if frame.get("parentId"):
                return
            self.document = None
            self.state = "unconfirmed"
            if frame.get("unreachableUrl"):
                self.document = None
                self.set_reason("unreachable")
                self.host = self.url_host(frame["unreachableUrl"]) or self.host
            elif frame["url"].startswith("chrome-error:"):
                self.fail("chrome-error")
            elif frame["url"].startswith(("https://", "http://")):
                self.reason = ""
                self.host = self.url_host(frame["url"]) or self.host
                self.document = frame["id"], frame["loaderId"]
        elif (method == "Page.lifecycleEvent"
              and params.get("name") in ("DOMContentLoaded", "load")):
            if self.document == (params.get("frameId"), params.get("loaderId")):
                self.reason = ""
                self.state = "loaded"
        elif method == "Page.interstitialShown":
            self.fail("interstitial")

    def details(self):
        fields = []
        if self.reason:
            fields.append("reason=" + self.reason)
        if self.host:
            fields.append("host=" + self.host)
        if self.http_status:
            fields.append(f"http={self.http_status}")
        return " ".join(fields)


async def pipe_reader(file):
    reader = asyncio.StreamReader(limit=1024 * 1024)
    transport, _ = await asyncio.get_running_loop().connect_read_pipe(
        lambda: asyncio.StreamReaderProtocol(reader), file)
    return reader, transport


class Browser:
    """One isolated Chromium child. Use inherited DevTools pipes, never a debug port."""
    def __init__(self):
        self.pid = self.profile = self.events = self.command_fd = None
        self.seq = 0
        self.session = None
        self.navigation = Navigation()

    def running(self):
        if self.pid and os.waitpid(self.pid, os.WNOHANG)[0]:
            self.pid = None
        return self.pid is not None

    async def launch(self, executable, port):
        self.profile = tempfile.TemporaryDirectory(prefix="wifi-fix-browser.")
        args = browser_args(executable, self.profile.name, port)
        read_cmd, self.command_fd = os.pipe()
        read_events, write_events = os.pipe()
        # Chromium reads fd 3 and writes fd 4. All other pipe ends are CLOEXEC.
        actions = [(os.POSIX_SPAWN_OPEN, fd, os.devnull, os.O_RDWR, 0) for fd in range(3)]
        actions += [(os.POSIX_SPAWN_DUP2, read_cmd, 3),
                    (os.POSIX_SPAWN_DUP2, write_events, 4)]
        try:
            keep = ("HOME", "USER", "LOGNAME", "TMPDIR", "PATH", "LANG", "__CF_USER_TEXT_ENCODING")
            env = {name: os.environ[name] for name in keep if name in os.environ}
            self.pid = os.posix_spawn(executable, args, env, file_actions=actions)
        except BaseException:
            os.close(read_events)
            raise
        finally:
            os.close(read_cmd)
            os.close(write_events)
        self.reader, self.events = await pipe_reader(os.fdopen(read_events, "rb", 0))
        os.set_blocking(self.command_fd, False)

    async def receive(self):
        data = await self.reader.readuntil(b"\0")
        message = json.loads(data[:-1])
        if self.session and message.get("sessionId") == self.session:
            self.navigation.observe(message)
        return message

    async def call(self, method, **params):
        self.seq += 1
        message = dict(id=self.seq, method=method, params=params)
        if self.session:
            message["sessionId"] = self.session
        buf = json.dumps(message).encode() + b"\0"
        while buf:
            try:
                buf = buf[os.write(self.command_fd, buf):]
            except BlockingIOError:
                await asyncio.sleep(0.01)
        while True:
            reply = await self.receive()
            if reply.get("id") == self.seq:
                if "error" in reply:
                    raise OSError("browser refused command")
                return reply["result"]

    async def navigate(self, url):
        # No web request before observing the new page. A one-time URL is sent
        # exactly once and is never put on the command line or pre-fetched.
        while True:
            targets = (await self.call("Target.getTargets"))["targetInfos"]
            target = next((t for t in targets if t["type"] == "page"
                           and t["url"] in ("", "about:blank", "chrome://newtab/")), None)
            if target:
                break
            await asyncio.sleep(0.1)
        attached = await self.call("Target.attachToTarget", targetId=target["targetId"], flatten=True)
        self.session = attached["sessionId"]
        await self.call("Page.enable")
        frame_tree = await self.call("Page.getFrameTree")
        self.navigation.start(frame_tree["frameTree"]["frame"]["id"], url)
        await self.call("Network.enable")
        await self.call("Page.setLifecycleEventsEnabled", enabled=True)
        result = await self.call("Page.navigate", url=url)
        outcome = self.navigation.navigate_result(result)
        if outcome:
            return outcome
        while self.navigation.state == "unconfirmed":
            await self.receive()
        return self.navigation.state

    async def drain(self):
        # Keep draining Page and Network events until the browser closes.
        with contextlib.suppress(EOFError, OSError, ValueError, asyncio.LimitOverrunError):
            while await self.reader.read(65536):
                pass

    async def close(self):
        if self.command_fd is not None:
            os.close(self.command_fd)
        if self.events:
            self.events.close()
        for sig in (signal.SIGTERM, signal.SIGKILL):
            if not self.running():
                break
            with contextlib.suppress(ProcessLookupError):
                os.kill(self.pid, sig)
            for _ in range(20):
                if not self.running():
                    break
                await asyncio.sleep(0.1)
        if self.profile:
            self.profile.cleanup()


def valid_url(url):
    if not url or len(url) > 16384 or re.search(r"[\x00-\x20\x7f\\]", url):
        return False
    try:
        parts = urlsplit(url)
        return (parts.scheme in {"http", "https"} and parts.hostname
                and parts.username is None and parts.port != 0)
    except ValueError:
        return False


async def run_browser(browser, executable, port, url):
    try:
        await browser.launch(executable, port)
    except (OSError, ValueError):
        print("unavailable", flush=True)
        return
    print("started", flush=True)
    try:
        state = await asyncio.wait_for(browser.navigate(url), 20)
    except asyncio.TimeoutError:
        browser.navigation.set_reason("navigation-timeout")
        state = "unconfirmed"
    except (EOFError, OSError, ValueError, KeyError, asyncio.LimitOverrunError):
        browser.navigation.set_reason("cdp-error" if browser.running() else "browser-closed")
        state = "failed" if browser.running() else "closed"
    details = browser.navigation.details()
    print(state + ((" " + details) if details else ""), flush=True)
    await browser.drain()


async def control(relay, port, browser):
    reader, handle = await pipe_reader(sys.stdin.buffer)
    launch = None
    try:
        print(f"READY {port}", flush=True)
        while True:
            command = await reader.readline()
            if command == b"OPEN\n" and launch is None:
                executable = os.fsdecode((await reader.readline()).rstrip(b"\n"))
                url = (await reader.readline()).rstrip(b"\n").decode("utf-8")
                if not os.path.isabs(executable) or not valid_url(url):
                    print("unavailable", flush=True)
                    continue
                launch = asyncio.create_task(run_browser(browser, executable, port, url))
            elif command == b"STATE\n":
                print("alive" if browser.running() else "closed", flush=True)
            elif command == b"STATS\n":
                print(relay.connected, relay.failed, relay.received, flush=True)
            elif command == b"DIAG\n" or command.startswith(b"DIAG "):
                priority = command[5:].strip().decode("ascii", "ignore") or None
                for line in relay.dial.diagnostic_lines(priority):
                    print(line, flush=True)
                print("END", flush=True)
            else:  # STOP or parent pipe closed
                return
    finally:
        handle.close()
        if launch:
            launch.cancel()
            await asyncio.gather(launch, return_exceptions=True)


async def serve(device, source, resolvers):
    if sys.platform != "darwin":
        raise OSError("macOS required")
    # Verify both socket kinds before offering the port to any client.
    for kind in (socket.SOCK_DGRAM, socket.SOCK_STREAM):
        bound_socket(device, source, kind).close()
    relay = Relay(BoundDialer(device, source, resolvers), handshake_timeout=8)
    browser = Browser()
    port = await relay.start()
    task = asyncio.create_task(control(relay, port, browser))
    loop = asyncio.get_running_loop()
    for sig in (signal.SIGHUP, signal.SIGINT, signal.SIGTERM):
        loop.add_signal_handler(sig, task.cancel)
    try:
        await asyncio.wait_for(task, 900)
    finally:
        await asyncio.gather(relay.close(), browser.close())


if __name__ == "__main__":
    os.umask(0o077)
    try:
        asyncio.run(serve(sys.argv[1], sys.argv[2], sys.argv[3:]))
    except (IndexError, OSError, ValueError, asyncio.CancelledError, asyncio.TimeoutError):
        sys.exit(1)
