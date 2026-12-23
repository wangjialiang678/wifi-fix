"""Opt-in macOS bind/readback test. No upstream connections or DNS requests."""

import asyncio
import contextlib
import re
import socket
import subprocess
import sys
from pathlib import Path

BIN = Path(__file__).resolve().parents[1] / "bin"
sys.path.insert(0, str(BIN))
import wifi_transport as transport


class CheckFailure(Exception):
    pass


def wifi_device_and_source():
    listing = subprocess.run(["networksetup", "-listnetworkserviceorder"],
                             capture_output=True, text=True, timeout=5, check=True)
    devices = re.findall(r"Hardware Port:\s*(?:Wi-Fi|AirPort),\s*Device:\s*(en\d+)\)",
                         listing.stdout)
    for device in devices:
        result = subprocess.run(["ipconfig", "getifaddr", device],
                                capture_output=True, text=True, timeout=5)
        if result.returncode == 0 and transport.usable_ip(result.stdout.strip()):
            return device, result.stdout.strip()
    raise CheckFailure("address" if devices else "interface")


def check_bound_sockets(device, source):
    index = socket.if_nametoindex(device)
    for kind in (socket.SOCK_DGRAM, socket.SOCK_STREAM):
        with transport.bound_socket(device, source, kind) as sock:
            if (sock.getsockopt(socket.IPPROTO_IP, getattr(socket, "IP_BOUND_IF", 25)) != index
                    or sock.getsockname()[0] != source
                    or sock.getsockopt(socket.SOL_SOCKET, socket.SO_TYPE) != kind
                    or sock.getblocking()):
                raise CheckFailure("binding")


async def check_transport_child(device, source):
    proc = await asyncio.create_subprocess_exec(
        sys.executable, "-IBu", str(BIN / "wifi_transport.py"), device, source,
        stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE,
        stderr=asyncio.subprocess.DEVNULL,
    )
    try:
        line = await asyncio.wait_for(proc.stdout.readline(), 5)
        fields = line.strip().split()
        if not (line.endswith(b"\n") and len(fields) == 2 and fields[0] == b"READY"
                and fields[1].isdigit() and 1024 <= int(fields[1]) <= 65535):
            raise CheckFailure("child_protocol")
        proc.stdin.write(b"STOP\n")
        await proc.stdin.drain()
        if await asyncio.wait_for(proc.wait(), 5) != 0:
            raise CheckFailure("child_exit")
    finally:
        if proc.returncode is None:
            with contextlib.suppress(ProcessLookupError):
                proc.terminate()
            try:
                await asyncio.wait_for(proc.wait(), 2)
            except asyncio.TimeoutError:
                with contextlib.suppress(ProcessLookupError):
                    proc.kill()
                await proc.wait()


def main():
    try:
        if sys.platform != "darwin":
            raise CheckFailure("platform")
        device, source = wifi_device_and_source()
        check_bound_sockets(device, source)
        asyncio.run(check_transport_child(device, source))
    except Exception as exc:
        category = str(exc) if isinstance(exc, CheckFailure) else type(exc).__name__
        print("darwin-check result=fail category=" + category)
        return 1
    print("darwin-check interfaces=1 sockets=2 processes=1 cleaned=1 result=ok")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
