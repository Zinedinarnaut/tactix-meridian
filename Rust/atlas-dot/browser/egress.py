"""Dot's only exit from the browser network namespace. No request logging."""
import asyncio
import ipaddress
import os
import re
import socket

SOCKET = "/run/atlas-dot-egress.sock"
PORT = 18881
LABEL = re.compile(r"[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?", re.ASCII)
LOCAL = {"local", "lan", "test", "internal", "localdomain", "onion", "home", "arpa", "invalid"}
MAX_TRANSFER = 24 * 1024 * 1024


def parse_target(line):
    match = re.fullmatch(rb"CONNECT ([a-zA-Z0-9.-]{1,253}):443 HTTP/1\.[01]\r\n", line)
    if not match:
        raise ValueError()
    name = match[1].decode("ascii").lower()
    parts = name.split(".")
    if (len(parts) < 2 or any(not LABEL.fullmatch(p) for p in parts)
            or not parts[-1][0].isalpha() or parts[-1] in LOCAL
            or name.endswith((".ts.net", ".localhost", ".home.arpa", ".localdomain"))):
        raise ValueError()
    return name


def pin(addresses):
    # Reject the entire result if any A record isn't public. Connect only to
    # the checked numeric IP, never resolve a second time during connection.
    result = []
    for addr in addresses:
        ip = ipaddress.IPv4Address(addr)
        if (not ip.is_global or ip.is_multicast or ip.is_reserved
                or ip in ipaddress.IPv4Network("192.0.0.0/24")
                or ip in ipaddress.IPv4Network("192.88.99.0/24")):
            raise ValueError()
        result.append(str(ip))
    if not result:
        raise ValueError()
    return list(dict.fromkeys(result))


async def connect(reader, writer):
    async with asyncio.timeout(6):
        host = parse_target(await reader.readline())
        length = 0
        while (line := await reader.readline()) != b"\r\n":
            length += len(line)
            if not line or length > 4096:
                raise ValueError()
        infos = await asyncio.get_running_loop().getaddrinfo(
            host + ".", 443, family=socket.AF_INET, type=socket.SOCK_STREAM)
        for addr in pin(entry[4][0] for entry in infos)[:3]:
            try:
                remote = await asyncio.wait_for(asyncio.open_connection(
                    addr, 443, family=socket.AF_INET, flags=socket.AI_NUMERICHOST), 1.6)
            except OSError:
                continue
            writer.write(b"HTTP/1.1 200 Connection Established\r\n\r\n")
            return remote
        raise ValueError()


async def tunnel(src, dest):
    total = 0
    while block := await asyncio.wait_for(src.read(32_768), 30):
        total += len(block)
        if total > MAX_TRANSFER:
            break
        dest.write(block)
        await dest.drain()


def accept(handler, limit):
    """Use the same bounded, back-pressured pump on both sides of the socket."""
    permits = asyncio.Semaphore(limit)

    async def handle(reader, writer):
        peer = None
        tasks = []
        try:
            if permits.locked():
                return
            async with permits, asyncio.timeout(90):
                peer, out = await handler(reader, writer)
                tasks = [asyncio.create_task(tunnel(reader, out)),
                         asyncio.create_task(tunnel(peer, writer))]
                await asyncio.wait(tasks, return_when=asyncio.FIRST_COMPLETED)
        except (OSError, ValueError, TimeoutError):
            if peer is None:
                writer.write(b"HTTP/1.1 403 Forbidden\r\nConnection: close\r\n\r\n")
        finally:
            writer.close()
            if peer is not None:
                out.close()
            for task in tasks:
                task.cancel()
            await asyncio.gather(*tasks, return_exceptions=True)

    return handle


async def local_proxy():
    # Loopback belongs only to the browser's private network namespace.
    async def bridge(reader, writer):
        return await asyncio.open_unix_connection(SOCKET)
    return await asyncio.start_server(accept(bridge, 48), "127.0.0.1", PORT)


def activated():
    if os.environ.get("LISTEN_PID") != str(os.getpid()) or os.environ.get("LISTEN_FDS") != "1":
        raise RuntimeError("Expected one systemd socket")
    return socket.socket(fileno=3)


async def main():
    server = await asyncio.start_unix_server(accept(connect, 48), sock=activated(), limit=8192)
    async with server:
        await server.serve_forever()


if __name__ == "__main__":
    asyncio.run(main())
