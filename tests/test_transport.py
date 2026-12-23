"""Offline integration tests for wifi_transport."""

import asyncio
import ipaddress
import json
import shutil
import socket
import ssl
import struct
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock


BIN = Path(__file__).resolve().parents[1] / "bin"
sys.path.insert(0, str(BIN))
import wifi_transport as t  # noqa: E402


class AddressAndDnsTests(unittest.TestCase):
    def test_usable_ip_rejects_fake_and_non_routable_addresses(self):
        for address in (
            "198.18.0.1", "198.19.255.254", "127.0.0.1", "0.0.0.0",
            "169.254.2.3", "224.0.0.1", "255.255.255.255", "not-an-ip",
        ):
            with self.subTest(address=address):
                self.assertFalse(t.usable_ip(address))
        self.assertTrue(t.usable_ip("1.1.1.1"))
        self.assertTrue(t.usable_ip("8.8.8.8"))

    @staticmethod
    def wire_name(name):
        return b"".join(bytes((len(part),)) + part.encode("ascii") for part in name.split(".")) + b"\x00"

    @classmethod
    def a_record(cls, owner, address):
        raw_ip = ipaddress.IPv4Address(address).packed
        return cls.wire_name(owner) + struct.pack("!HHIH", 1, 1, 30, 4) + raw_ip

    @classmethod
    def response(cls, txid, question, records):
        q = cls.wire_name(question) + struct.pack("!HH", 1, 1)
        header = struct.pack("!HHHHHH", txid, 0x8180, 1, len(records), 0, 0)
        return header + q + b"".join(records)

    def test_dns_answers_returns_only_matching_valid_a_records(self):
        valid = b"\xc0\x0c" + struct.pack("!HHIH", 1, 1, 30, 4) + ipaddress.IPv4Address("8.8.8.8").packed
        malformed = b"\xc0\x0c" + struct.pack("!HHIH", 1, 1, 30, 3) + b"\x08\x08\x08"
        packet = self.response(0x4A31, "portal.example", [
            valid, malformed, self.a_record("unrelated.example", "1.1.1.1"),
        ])
        self.assertEqual(t.dns_answers(packet, 0x4A31, "portal.example"), ["8.8.8.8"])

    def test_dns_answers_preserves_fake_ip_for_later_diagnostics(self):
        packet = self.response(0x4A31, "portal.example", [
            self.a_record("portal.example", "198.18.1.1"),
        ])
        self.assertEqual(t.dns_answers(packet, 0x4A31, "portal.example"), ["198.18.1.1"])

    def test_dns_answers_rejects_wrong_transaction_or_question(self):
        valid = b"\xc0\x0c" + struct.pack("!HHIH", 1, 1, 30, 4) + ipaddress.IPv4Address("8.8.8.8").packed
        packet = self.response(0x4A31, "portal.example", [valid])
        for txid, name in ((0x4A32, "portal.example"), (0x4A31, "other.example")):
            with self.subTest(txid=txid, name=name):
                try:
                    result = t.dns_answers(packet, txid, name)
                except ValueError:
                    result = []
                self.assertEqual(result, [])


class BoundSocketTests(unittest.TestCase):
    class FakeSocket:
        def __init__(self, fail=None):
            self.fail = fail
            self.options = []
            self.binds = []
            self.blocking = True
            self.closed = False

        def setsockopt(self, level, option, value):
            self.options.append((level, option, value))
            if self.fail == "setsockopt":
                raise OSError("interface bind failed")

        def getsockopt(self, level, option):
            if self.fail == "getsockopt":
                return 8
            return 7

        def bind(self, address):
            self.binds.append(address)
            if self.fail == "bind":
                raise OSError("source bind failed")

        def setblocking(self, value):
            self.blocking = value

        def close(self):
            self.closed = True

    def make_bound(self, kind, fail=None):
        fake = self.FakeSocket(fail)
        with mock.patch.object(t.socket, "IP_BOUND_IF", 25, create=True), \
                mock.patch.object(t.socket, "if_nametoindex", return_value=7), \
                mock.patch.object(t.socket, "socket", return_value=fake) as factory:
            result = t.bound_socket("en0", "8.8.4.4", kind)
        self.assertIs(result, fake)
        self.assertEqual(factory.call_args.args[:2], (t.socket.AF_INET, kind))
        return fake

    def test_udp_and_tcp_are_interface_bound_source_bound_and_nonblocking(self):
        for kind in (t.socket.SOCK_DGRAM, t.socket.SOCK_STREAM):
            with self.subTest(kind=kind):
                fake = self.make_bound(kind)
                self.assertIn((t.socket.IPPROTO_IP, 25, 7), fake.options)
                self.assertEqual(fake.binds, [("8.8.4.4", 0)])
                self.assertFalse(fake.blocking)
                self.assertFalse(fake.closed)

    def test_binding_or_readback_failure_closes_socket_without_fallback(self):
        for failure in ("setsockopt", "getsockopt", "bind"):
            with self.subTest(failure=failure):
                fake = self.FakeSocket(failure)
                with mock.patch.object(t.socket, "IP_BOUND_IF", 25, create=True), \
                        mock.patch.object(t.socket, "if_nametoindex", return_value=7), \
                        mock.patch.object(t.socket, "socket", return_value=fake) as factory:
                    with self.assertRaises(OSError):
                        t.bound_socket("en0", "8.8.4.4", t.socket.SOCK_DGRAM)
                self.assertTrue(fake.closed)
                factory.assert_called_once()


class BoundDialerTests(unittest.IsolatedAsyncioTestCase):
    async def test_resolve_uses_dhcp_dns_order_and_filters_fake_answers(self):
        dialer = t.BoundDialer("en0", "8.8.4.4", ["192.0.2.1", "192.0.2.2"])
        calls = []

        async def query(server, host):
            calls.append((server, host))
            if server == "192.0.2.1":
                return ["198.18.0.4", "127.0.0.1"]
            return ["8.8.8.8", "1.1.1.1", "198.19.0.1"]

        dialer.query = query
        self.assertEqual(await dialer.resolve("portal.test"), ["8.8.8.8", "1.1.1.1"])
        self.assertEqual(calls, [
            ("192.0.2.1", "portal.test"),
            ("192.0.2.2", "portal.test"),
        ])
        self.assertEqual(dialer.fake_ip_hits["portal.test"], ["198.18.0.4", "198.19.0.1"])
        self.assertIn("fake=198.18.0.4", "\n".join(dialer.diagnostic_lines("portal.test")))

    async def test_resolve_rejects_fake_ip_literal_without_dns_query(self):
        dialer = t.BoundDialer("en0", "8.8.4.4", ["192.0.2.1"])
        calls = []

        async def query(server, host):
            calls.append((server, host))
            return ["8.8.8.8"]

        dialer.query = query
        with self.assertRaises(OSError):
            await dialer.resolve("198.18.1.1")
        self.assertEqual(calls, [])

    async def test_resolve_raises_when_all_dns_answers_are_fake(self):
        dialer = t.BoundDialer("en0", "8.8.4.4", ["192.0.2.1", "192.0.2.2"])

        async def query(server, host):
            return ["198.18.1.1", "127.0.0.1"]

        dialer.query = query
        with self.assertRaises(OSError):
            await dialer.resolve("portal.test")

    async def test_failed_resolution_does_not_reuse_previous_success_snapshot(self):
        dialer = t.BoundDialer("en0", "8.8.4.4", ["192.0.2.1"])
        answers = ["8.8.8.8"]

        async def query(server, host):
            return list(answers)

        dialer.query = query
        self.assertEqual(await dialer.resolve("portal.test"), ["8.8.8.8"])
        answers[:] = ["198.18.1.1"]
        with self.assertRaises(OSError):
            await dialer.resolve("portal.test")
        self.assertEqual(dialer.dns["portal.test"], ("192.0.2.1", [], ["198.18.1.1"]))

    async def test_inflight_resolution_does_not_clear_completed_snapshot(self):
        dialer = t.BoundDialer("en0", "8.8.4.4", ["192.0.2.1"])
        dialer.dns["portal.test"] = ("192.0.2.1", ["1.1.1.1"], ["1.1.1.1"])
        entered = asyncio.Event()
        release = asyncio.Event()

        async def query(server, host):
            entered.set()
            await release.wait()
            return ["198.18.1.1"]

        dialer.query = query
        task = asyncio.create_task(dialer.resolve("portal.test"))
        await entered.wait()
        self.assertEqual(dialer.dns["portal.test"], ("192.0.2.1", ["1.1.1.1"], ["1.1.1.1"]))
        release.set()
        with self.assertRaises(OSError):
            await task

    async def test_diagnostics_aggregate_dns_failures_without_query_values(self):
        dialer = t.BoundDialer("en0", "8.8.4.4", ["192.0.2.1"])

        async def query(server, host):
            return ["198.18.1.1"]

        dialer.query = query
        with self.assertRaises(OSError):
            await dialer("portal.test", 80)
        lines = dialer.diagnostic_lines()
        self.assertEqual(sum(line.startswith("DIRECT_FAIL ") for line in lines), 1)
        self.assertIn("DIRECT_FAIL host=portal.test port=80 reason=dns-error count=1", lines)
        self.assertIn("DNS host=portal.test server=192.0.2.1 answers=198.18.1.1 usable=none errors=none fake=198.18.1.1", lines)
        self.assertLessEqual(len(lines), 10)

    async def test_portal_diagnostics_outrank_high_frequency_connectivity_checks(self):
        dialer = t.BoundDialer("en0", "8.8.4.4", ["192.0.2.1"])
        dialer.failures[("captive.apple.com", 80, "connect-timeout")] = 20
        dialer.failures[("portal.test", 443, "connect-reset")] = 1
        dialer.dns["portal.test"] = ("192.0.2.1", [], ["198.18.1.1"])
        dialer.fake_ip_hits["portal.test"] = ["198.18.1.1"]
        lines = dialer.diagnostic_lines("portal.test")
        self.assertEqual(lines[0], "DIRECT_FAIL host=portal.test port=443 reason=connect-reset count=1")
        self.assertIn("DNS host=portal.test server=192.0.2.1 answers=198.18.1.1 usable=none errors=none fake=198.18.1.1", lines)

    async def test_successful_portal_dns_is_not_truncated_by_other_failures(self):
        dialer = t.BoundDialer("en0", "8.8.4.4", ["192.0.2.1"])
        dialer.successes[("portal.test", "1.1.1.1", 443)] = 1
        dialer.dns["portal.test"] = ("192.0.2.1", ["1.1.1.1"], ["1.1.1.1"])
        for index in range(5):
            dialer.failures[(f"other{index}.test", 80, "connect-timeout")] = 10
        lines = dialer.diagnostic_lines("portal.test")
        self.assertIn("DNS host=portal.test server=192.0.2.1 answers=1.1.1.1 usable=1.1.1.1 errors=none", lines)

    async def test_invalid_host_cannot_inject_diagnostic_lines(self):
        dialer = t.BoundDialer("en0", "8.8.4.4", ["192.0.2.1"])
        with self.assertRaises(ValueError):
            await dialer("portal.test\nEND", 80)
        self.assertEqual(dialer.diagnostic_lines(), [])


class SocksRelayTests(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.relays = []
        self.servers = []

    async def asyncTearDown(self):
        for relay in reversed(self.relays):
            await relay.close()
        for server in reversed(self.servers):
            server.close()
            await server.wait_closed()

    async def server(self, handler):
        server = await asyncio.start_server(handler, "127.0.0.1", 0)
        self.servers.append(server)
        return server.sockets[0].getsockname()[1]

    async def relay_to(self, target_port, *, host="portal.test", handshake_timeout=1, idle_timeout=10):
        async def dial(requested_host, requested_port):
            if requested_host != host:
                raise OSError("unexpected test hostname")
            return await asyncio.open_connection("127.0.0.1", target_port)

        relay = t.Relay(dial, handshake_timeout=handshake_timeout, idle_timeout=idle_timeout)
        port = await relay.start()
        self.relays.append(relay)
        return port, relay

    @staticmethod
    async def socks_reply(reader):
        head = await reader.readexactly(4)
        if head[3] == 1:
            await reader.readexactly(6)
        elif head[3] == 4:
            await reader.readexactly(18)
        elif head[3] == 3:
            length = (await reader.readexactly(1))[0]
            await reader.readexactly(length + 2)
        else:
            raise AssertionError("unexpected SOCKS5 reply address type")
        return head[1]

    async def connect_socks(self, relay_port, host="portal.test", target_port=80):
        reader, writer = await asyncio.open_connection("127.0.0.1", relay_port)
        writer.write(b"\x05\x01\x00")
        await writer.drain()
        self.assertEqual(await asyncio.wait_for(reader.readexactly(2), 1), b"\x05\x00")
        raw_host = host.encode("ascii")
        writer.write(b"\x05\x01\x00\x03" + bytes((len(raw_host),)) + raw_host + target_port.to_bytes(2, "big"))
        await writer.drain()
        self.assertEqual(await asyncio.wait_for(self.socks_reply(reader), 2), 0)
        return reader, writer

    @staticmethod
    async def http_request(reader, writer, request):
        writer.write(request)
        await writer.drain()
        head = await reader.readuntil(b"\r\n\r\n")
        headers = {}
        for line in head.decode("iso-8859-1").split("\r\n")[1:]:
            if ":" in line:
                key, value = line.split(":", 1)
                headers[key.strip().lower()] = value.strip()
        body = await reader.readexactly(int(headers.get("content-length", "0")))
        return head.decode("iso-8859-1"), body

    async def test_socks_domain_connect_carries_post_cookie_redirect_and_resource(self):
        requests = []

        async def http_handler(reader, writer):
            try:
                while True:
                    head = await reader.readuntil(b"\r\n\r\n")
                    lines = head.decode("iso-8859-1").split("\r\n")
                    method, path, _ = lines[0].split(" ", 2)
                    headers = {}
                    for line in lines[1:]:
                        if ":" in line:
                            key, value = line.split(":", 1)
                            headers[key.strip().lower()] = value.strip()
                    body = await reader.readexactly(int(headers.get("content-length", "0")))
                    requests.append((method, path, headers, body))
                    route = path.split("?", 1)[0]
                    if route == "/login":
                        response = b"HTTP/1.1 302 Found\r\nLocation: /welcome\r\nSet-Cookie: portal=ok; Path=/\r\nContent-Length: 0\r\n\r\n"
                    elif route == "/welcome":
                        response = b"HTTP/1.1 200 OK\r\nContent-Length: 7\r\n\r\nwelcome"
                    else:
                        payload = b"body{color:black}"
                        response = b"HTTP/1.1 200 OK\r\nContent-Type: text/css\r\nContent-Length: " + str(len(payload)).encode() + b"\r\n\r\n" + payload
                    writer.write(response)
                    await writer.drain()
            except (asyncio.IncompleteReadError, ConnectionError):
                pass
            finally:
                writer.close()
                await writer.wait_closed()

        target = await self.server(http_handler)
        relay_port, _ = await self.relay_to(target)
        reader, writer = await self.connect_socks(relay_port)
        body = b"username=guest&password=secret"
        head, response_body = await self.http_request(
            reader, writer,
            b"POST /login?continue=%2Fwelcome HTTP/1.1\r\nHost: portal.test\r\nCookie: session=browser\r\nContent-Type: application/x-www-form-urlencoded\r\nContent-Length: "
            + str(len(body)).encode() + b"\r\n\r\n" + body,
        )
        self.assertIn("302 Found", head)
        self.assertIn("Location: /welcome", head)
        self.assertEqual(response_body, b"")
        _, page = await self.http_request(
            reader, writer,
            b"GET /welcome HTTP/1.1\r\nHost: portal.test\r\nCookie: portal=ok\r\n\r\n",
        )
        self.assertEqual(page, b"welcome")
        _, resource = await self.http_request(
            reader, writer,
            b"GET /asset.css HTTP/1.1\r\nHost: portal.test\r\nCookie: portal=ok\r\n\r\n",
        )
        self.assertEqual(resource, b"body{color:black}")
        self.assertEqual([item[:2] for item in requests], [
            ("POST", "/login?continue=%2Fwelcome"),
            ("GET", "/welcome"),
            ("GET", "/asset.css"),
        ])
        self.assertEqual(requests[0][2]["host"], "portal.test")
        self.assertEqual(requests[0][2]["cookie"], "session=browser")
        self.assertEqual(requests[0][3], body)
        self.assertEqual(requests[1][2]["cookie"], "portal=ok")
        writer.close()
        await writer.wait_closed()

    async def test_handshake_and_upstream_connect_time_out(self):
        async def stalled_dial(host, port):
            await asyncio.sleep(5)

        relay = t.Relay(stalled_dial, handshake_timeout=0.1, idle_timeout=10)
        relay_port = await relay.start()
        self.relays.append(relay)

        reader, writer = await asyncio.open_connection("127.0.0.1", relay_port)
        self.assertEqual(await asyncio.wait_for(reader.read(), 1), b"")
        writer.close()
        await writer.wait_closed()

        reader, writer = await asyncio.open_connection("127.0.0.1", relay_port)
        writer.write(b"\x05\x01\x00")
        await writer.drain()
        self.assertEqual(await asyncio.wait_for(reader.readexactly(2), 1), b"\x05\x00")
        raw_host = b"portal.test"
        writer.write(b"\x05\x01\x00\x03" + bytes((len(raw_host),)) + raw_host + b"\x00\x50")
        await writer.drain()
        try:
            status = await asyncio.wait_for(self.socks_reply(reader), 1)
        except (asyncio.IncompleteReadError, ConnectionError):
            status = None
        self.assertTrue(status is None or status != 0)
        writer.close()
        await writer.wait_closed()

    async def test_idle_timeout_closes_both_sides(self):
        upstream_closed = asyncio.Event()

        async def wait_for_close(reader, writer):
            try:
                await reader.read()
            finally:
                upstream_closed.set()
                writer.close()
                await writer.wait_closed()

        target = await self.server(wait_for_close)
        relay_port, _ = await self.relay_to(target, idle_timeout=0.1)
        reader, writer = await self.connect_socks(relay_port)
        self.assertEqual(await asyncio.wait_for(reader.read(), 1), b"")
        await asyncio.wait_for(upstream_closed.wait(), 1)
        writer.close()
        await writer.wait_closed()

    async def test_peer_eof_and_relay_close_clean_up_the_other_side(self):
        upstream_closed = asyncio.Event()

        async def wait_for_close(reader, writer):
            try:
                await reader.read()
            finally:
                upstream_closed.set()
                writer.close()
                await writer.wait_closed()

        target = await self.server(wait_for_close)
        relay_port, relay = await self.relay_to(target)
        reader, writer = await self.connect_socks(relay_port)
        writer.close()
        await writer.wait_closed()
        await asyncio.wait_for(upstream_closed.wait(), 1)

        second_upstream_closed = asyncio.Event()

        async def wait_for_second_close(reader, writer):
            try:
                await reader.read()
            finally:
                second_upstream_closed.set()
                writer.close()
                await writer.wait_closed()

        second_target = await self.server(wait_for_second_close)
        second_port, second_relay = await self.relay_to(second_target)
        second_reader, second_writer = await self.connect_socks(second_port)
        await second_relay.close()
        self.assertEqual(await asyncio.wait_for(second_reader.read(), 1), b"")
        await asyncio.wait_for(second_upstream_closed.wait(), 1)
        second_writer.close()
        await second_writer.wait_closed()


class TlsRelayTests(unittest.IsolatedAsyncioTestCase):
    @classmethod
    def setUpClass(cls):
        openssl = shutil.which("openssl")
        if not openssl:
            raise unittest.SkipTest("openssl is required to create the local test certificate")
        cls.temp = tempfile.TemporaryDirectory(prefix="wifi-transport-tls-")
        cls.cert = str(Path(cls.temp.name) / "server.pem")
        cls.key = str(Path(cls.temp.name) / "server.key")
        config = Path(cls.temp.name) / "openssl.cnf"
        config.write_text(
            "[req]\nprompt=no\ndistinguished_name=dn\nx509_extensions=extensions\n"
            "[dn]\nCN=portal.test\n"
            "[extensions]\nsubjectAltName=DNS:portal.test\nbasicConstraints=critical,CA:TRUE\n"
            "keyUsage=critical,digitalSignature,keyEncipherment,keyCertSign\n"
            "extendedKeyUsage=serverAuth\n"
        )
        subprocess.run(
            [openssl, "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-sha256", "-days", "1",
             "-keyout", cls.key, "-out", cls.cert, "-config", str(config)],
            check=True, capture_output=True, text=True, timeout=30,
        )

    @classmethod
    def tearDownClass(cls):
        if hasattr(cls, "temp"):
            cls.temp.cleanup()

    async def asyncSetUp(self):
        self.relays = []
        self.servers = []

    async def asyncTearDown(self):
        for relay in reversed(self.relays):
            await relay.close()
        for server in reversed(self.servers):
            server.close()
            await server.wait_closed()

    async def test_tls_passthrough_checks_sni_and_form_body(self):
        requests = []
        sni_names = []
        server_context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        server_context.load_cert_chain(self.cert, self.key)
        server_context.set_servername_callback(
            lambda ssl_socket, server_name, context: sni_names.append(server_name)
        )

        async def tls_handler(reader, writer):
            try:
                head = await reader.readuntil(b"\r\n\r\n")
                lines = head.decode("iso-8859-1").split("\r\n")
                headers = {}
                for line in lines[1:]:
                    if ":" in line:
                        key, value = line.split(":", 1)
                        headers[key.strip().lower()] = value.strip()
                body = await reader.readexactly(int(headers.get("content-length", "0")))
                requests.append((lines[0], headers, body))
                writer.write(b"HTTP/1.1 200 OK\r\nContent-Length: 9\r\n\r\nsecure-ok")
                await writer.drain()
            finally:
                writer.close()
                await writer.wait_closed()

        server = await asyncio.start_server(tls_handler, "127.0.0.1", 0, ssl=server_context)
        self.servers.append(server)
        target = server.sockets[0].getsockname()[1]

        async def dial(host, port):
            self.assertEqual(host, "portal.test")
            return await asyncio.open_connection("127.0.0.1", target)

        relay = t.Relay(dial, handshake_timeout=2, idle_timeout=10)
        relay_port = await relay.start()
        self.relays.append(relay)

        def recv_exact(sock, count):
            result = bytearray()
            while len(result) < count:
                chunk = sock.recv(count - len(result))
                if not chunk:
                    raise AssertionError("unexpected EOF")
                result.extend(chunk)
            return bytes(result)

        def tls_client():
            raw = socket.create_connection(("127.0.0.1", relay_port), timeout=3)
            raw.settimeout(3)
            try:
                raw.sendall(b"\x05\x01\x00")
                if recv_exact(raw, 2) != b"\x05\x00":
                    raise AssertionError("SOCKS5 no-auth method was not selected")
                host = b"portal.test"
                raw.sendall(b"\x05\x01\x00\x03" + bytes((len(host),)) + host + target.to_bytes(2, "big"))
                reply = recv_exact(raw, 4)
                if reply[1] != 0:
                    raise AssertionError("SOCKS5 CONNECT failed")
                if reply[3] == 1:
                    remaining = 6
                elif reply[3] == 4:
                    remaining = 18
                elif reply[3] == 3:
                    remaining = recv_exact(raw, 1)[0] + 2
                else:
                    raise AssertionError("bad SOCKS5 address type")
                recv_exact(raw, remaining)
                client_context = ssl.create_default_context(cafile=self.cert)
                with client_context.wrap_socket(raw, server_hostname="portal.test") as secure:
                    body = b"email=guest%40example.test&token=local-only"
                    secure.sendall(
                        b"POST /login HTTP/1.1\r\nHost: portal.test\r\nContent-Type: application/x-www-form-urlencoded\r\nContent-Length: "
                        + str(len(body)).encode() + b"\r\n\r\n" + body
                    )
                    response = bytearray()
                    while b"\r\n\r\n" not in response:
                        chunk = secure.recv(4096)
                        if not chunk:
                            raise AssertionError("TLS response closed before headers")
                        response.extend(chunk)
                    header, payload = bytes(response).split(b"\r\n\r\n", 1)
                    while len(payload) < 9:
                        chunk = secure.recv(4096)
                        if not chunk:
                            raise AssertionError("TLS response body was truncated")
                        payload += chunk
                    return header, payload[:9]
            finally:
                raw.close()

        header, payload = await asyncio.to_thread(tls_client)
        self.assertIn(b"200 OK", header)
        self.assertEqual(payload, b"secure-ok")
        self.assertEqual(sni_names, ["portal.test"])
        self.assertEqual(requests[0][0], "POST /login HTTP/1.1")
        self.assertEqual(requests[0][1]["host"], "portal.test")
        self.assertEqual(requests[0][2], b"email=guest%40example.test&token=local-only")


class NavigationTests(unittest.TestCase):
    @staticmethod
    def frame_event(frame_id="main", loader_id="loader-1", url="http://portal.test/login", **extra):
        frame = {"id": frame_id, "loaderId": loader_id, "url": url}
        frame.update(extra)
        return {"method": "Page.frameNavigated", "params": {"frame": frame}}

    @staticmethod
    def load_event(frame_id="main", loader_id="loader-1", name="load"):
        return {
            "method": "Page.lifecycleEvent",
            "params": {"frameId": frame_id, "loaderId": loader_id, "name": name},
        }

    @staticmethod
    def network_event(method, request_id="request-1", frame_id="main", **extra):
        params = {"type": "Document", "requestId": request_id}
        if frame_id is not None:
            params["frameId"] = frame_id
        params.update(extra)
        return {"method": method, "params": params}

    def started_navigation(self):
        navigation = t.Navigation()
        navigation.start("main", "http://portal.test/main")
        navigation.observe(self.network_event(
            "Network.requestWillBeSent", documentURL="http://portal.test/main?token=must-not-leak",
        ))
        return navigation

    def test_only_matching_http_main_frame_load_confirms_navigation(self):
        navigation = t.Navigation()
        self.assertEqual(navigation.state, "unconfirmed")
        navigation.observe(self.frame_event())
        self.assertEqual(navigation.state, "unconfirmed")
        navigation.observe(self.load_event(frame_id="child"))
        navigation.observe(self.load_event(loader_id="different-loader"))
        navigation.observe(self.load_event(name="init"))
        self.assertEqual(navigation.state, "unconfirmed")
        navigation.observe(self.load_event())
        self.assertEqual(navigation.state, "loaded")

    def test_matching_main_frame_dom_content_loaded_confirms_navigation(self):
        navigation = t.Navigation()
        navigation.observe(self.frame_event())
        navigation.observe(self.load_event(name="DOMContentLoaded"))
        self.assertEqual(navigation.state, "loaded")

    def test_failure_details_include_reason_host_status_and_no_query(self):
        navigation = self.started_navigation()
        navigation.observe(self.network_event("Network.responseReceived", response={
            "url": "http://portal.test/main?token=must-not-leak",
            "status": 200,
            "remoteIPAddress": "127.0.0.1",
        }))
        navigation.observe(self.network_event(
            "Network.loadingFailed", frame_id=None, errorText="net::ERR_EMPTY_RESPONSE",
        ))
        self.assertEqual(navigation.state, "failed")
        self.assertEqual(navigation.details(), "reason=ERR_EMPTY_RESPONSE host=portal.test http=200")
        self.assertNotIn("must-not-leak", navigation.details())

    def test_iframe_failure_does_not_fail_main_document(self):
        navigation = self.started_navigation()
        navigation.observe(self.network_event("Network.responseReceived", response={
            "url": "http://portal.test/main", "status": 200,
        }))
        navigation.observe(self.frame_event())
        navigation.observe(self.network_event(
            "Network.loadingFailed", request_id="iframe-request", frame_id=None,
            errorText="net::ERR_EMPTY_RESPONSE",
        ))
        navigation.observe(self.load_event(name="DOMContentLoaded"))
        self.assertEqual(navigation.state, "loaded")
        self.assertEqual(navigation.details(), "host=portal.test http=200")

    def test_aborted_redirect_is_not_final_failure(self):
        navigation = self.started_navigation()
        navigation.observe(self.network_event("Network.loadingFailed", frame_id=None, errorText="net::ERR_ABORTED"))
        self.assertEqual(navigation.state, "unconfirmed")
        navigation.observe(self.frame_event())
        navigation.observe(self.load_event(name="DOMContentLoaded"))
        self.assertEqual(navigation.state, "loaded")
        self.assertEqual(navigation.reason, "")

    def test_page_navigate_aborted_result_waits_for_later_document(self):
        navigation = self.started_navigation()
        self.assertIsNone(navigation.navigate_result({"errorText": "net::ERR_ABORTED"}))
        self.assertEqual(navigation.state, "unconfirmed")
        navigation.observe(self.frame_event())
        navigation.observe(self.load_event(name="DOMContentLoaded"))
        self.assertEqual(navigation.state, "loaded")

    def test_new_main_request_invalidates_old_document_lifecycle(self):
        navigation = self.started_navigation()
        navigation.observe(self.frame_event(loader_id="old-loader"))
        navigation.observe(self.network_event(
            "Network.requestWillBeSent", request_id="new-request",
            documentURL="http://portal.test/next",
        ))
        self.assertIsNone(navigation.document)
        navigation.observe(self.load_event(loader_id="old-loader"))
        self.assertEqual(navigation.state, "unconfirmed")

    def test_specific_error_outranks_generic_and_aborted_reasons(self):
        navigation = self.started_navigation()
        navigation.set_reason("ERR_CONNECTION_RESET")
        navigation.fail("unreachable")
        self.assertEqual(navigation.reason, "ERR_CONNECTION_RESET")
        navigation = self.started_navigation()
        navigation.set_reason("unreachable")
        navigation.fail("ERR_EMPTY_RESPONSE")
        self.assertEqual(navigation.reason, "ERR_EMPTY_RESPONSE")
        navigation = self.started_navigation()
        navigation.set_reason("ERR_ABORTED")
        navigation.fail("chrome-error")
        self.assertEqual(navigation.reason, "chrome-error")

    def test_blank_main_frame_does_not_confirm_navigation(self):
        navigation = t.Navigation()
        navigation.observe(self.frame_event(loader_id="blank-loader", url="about:blank"))
        navigation.observe(self.load_event(loader_id="blank-loader"))
        self.assertEqual(navigation.state, "unconfirmed")

    def test_unreachable_waits_for_more_specific_network_failure(self):
        navigation = self.started_navigation()
        navigation.observe({
            "method": "Page.frameNavigated",
            "params": {
                "frame": {
                    "id": "main", "loaderId": "failed-loader",
                    "url": "chrome-error://chromewebdata/",
                    "unreachableUrl": "http://portal.test/login",
                },
            },
        })
        self.assertEqual(navigation.state, "unconfirmed")
        self.assertEqual(navigation.reason, "unreachable")
        navigation.observe(self.network_event(
            "Network.loadingFailed", frame_id=None, errorText="net::ERR_EMPTY_RESPONSE",
        ))
        self.assertEqual(navigation.state, "failed")
        self.assertEqual(navigation.reason, "ERR_EMPTY_RESPONSE")


class BrowserPipeTests(unittest.IsolatedAsyncioTestCase):
    MOCK_PROGRAM = r'''
import json
import os
import sys

LOG_PATH = __LOG_PATH__
state = {"argv": sys.argv[1:], "commands": []}

def save():
    with open(LOG_PATH, "w") as output:
        json.dump(state, output)

def send(message):
    data = json.dumps(message).encode() + b"\0"
    while data:
        written = os.write(4, data)
        data = data[written:]

save()
pending = bytearray()
while True:
    chunk = os.read(3, 65536)
    if not chunk:
        break
    pending.extend(chunk)
    while True:
        end = pending.find(b"\0")
        if end < 0:
            break
        message = json.loads(bytes(pending[:end]))
        del pending[:end + 1]
        state["commands"].append(message)
        save()
        method = message["method"]
        session = message.get("sessionId")
        if method == "Target.getTargets":
            result = {"targetInfos": [{
                "targetId": "mock-page",
                "type": "page",
                "url": "about:blank",
            }]}
        elif method == "Target.attachToTarget":
            result = {"sessionId": "mock-session"}
        elif method == "Page.getFrameTree":
            result = {"frameTree": {"frame": {"id": "main"}}}
        else:
            result = {}
        reply = {"id": message["id"], "result": result}
        if session:
            reply["sessionId"] = session
        send(reply)
        if method == "Page.navigate":
            url = message["params"]["url"]
            if url.endswith("/empty"):
                frame = {
                    "id": "main",
                    "loaderId": "mock-loader",
                    "url": "chrome-error://chromewebdata/",
                    "unreachableUrl": url,
                }
            else:
                frame = {"id": "main", "loaderId": "mock-loader", "url": url}
            send({
                "method": "Network.requestWillBeSent",
                "params": {
                    "type": "Document", "requestId": "mock-request", "frameId": "main",
                    "documentURL": url,
                },
                "sessionId": "mock-session",
            })
            send({
                "method": "Page.frameNavigated",
                "params": {"frame": frame},
                "sessionId": "mock-session",
            })
            if url.endswith("/empty"):
                send({
                    "method": "Network.loadingFailed",
                    "params": {
                        "type": "Document", "requestId": "mock-request",
                        "errorText": "net::ERR_EMPTY_RESPONSE",
                    },
                    "sessionId": "mock-session",
                })
            send({
                "method": "Page.lifecycleEvent",
                "params": {
                    "frameId": "main",
                    "loaderId": "mock-loader",
                    "name": "DOMContentLoaded",
                },
                "sessionId": "mock-session",
            })
'''

    async def run_mock_browser(self, url):
        with tempfile.TemporaryDirectory(prefix="wifi-transport-browser-") as temp:
            directory = Path(temp)
            executable = directory / "mock-browser"
            log = directory / "protocol.json"
            program = self.MOCK_PROGRAM.replace("__LOG_PATH__", repr(str(log)))
            executable.write_text("#!" + sys.executable + "\n" + program)
            executable.chmod(0o700)

            browser = t.Browser()
            await browser.launch(str(executable), 23145)
            profile = Path(browser.profile.name)
            self.assertEqual(profile.stat().st_mode & 0o777, 0o700)
            try:
                state = await asyncio.wait_for(browser.navigate(url), 3)
            finally:
                await browser.close()
            self.assertFalse(profile.exists())
            self.assertFalse(browser.running())
            recorded = json.loads(log.read_text())
            self.assertIn(f"--user-data-dir={profile}", recorded["argv"])
            return state, recorded

    async def test_browser_pipe_navigates_once_without_url_in_argv_and_reaps_child(self):
        url = "http://portal.test/login?token=mock-secret"
        state, recorded = await self.run_mock_browser(url)
        self.assertEqual(state, "loaded")
        navigations = [item for item in recorded["commands"] if item["method"] == "Page.navigate"]
        self.assertEqual(len(navigations), 1)
        self.assertEqual(navigations[0]["params"]["url"], url)
        args = recorded["argv"]
        self.assertNotIn(url, " ".join(args))
        self.assertNotIn("mock-secret", " ".join(args))
        for flag in ("--app=about:blank", "--remote-debugging-pipe",
                     "--proxy-server=socks5://127.0.0.1:23145",
                     "--proxy-bypass-list=<-loopback>",
                     "--host-resolver-rules=MAP * ~NOTFOUND, EXCLUDE 127.0.0.1",
                     "--disable-quic"):
            self.assertIn(flag, args)
        self.assertEqual(sum(arg.startswith("--user-data-dir=") for arg in args), 1)
        for flag in ("--no-proxy-server", "--ignore-certificate-errors", "--ignore-ssl-errors"):
            self.assertNotIn(flag, " ".join(args))

    async def test_browser_pipe_reports_empty_response_as_failed(self):
        state, recorded = await self.run_mock_browser("http://portal.test/empty")
        self.assertEqual(state, "failed")
        self.assertEqual(
            len([item for item in recorded["commands"] if item["method"] == "Page.navigate"]),
            1,
        )


if __name__ == "__main__":
    unittest.main()
