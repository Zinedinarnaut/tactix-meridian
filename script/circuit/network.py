"""Dedicated loopback workers. Only public identities travel through the pipes."""
import os
from pathlib import Path
import select
import socket
import subprocess
import time
from contextlib import ExitStack, contextmanager


ROOT = Path(__file__).resolve().parents[2]
BINARY = os.environ.get("ATLAS_CIRCUIT_BIN", str(ROOT / "Rust/atlas-circuit/target/debug/atlas-circuit"))
LOOPBACK = "127.0.0.1"
RELAYS = ("entry", "middle", "exit")
TIMEOUT = 8


def receive(sock, size):
    data = bytearray()
    while len(data) < size:
        chunk = sock.recv(size - len(data))
        if not chunk:
            raise RuntimeError("Connection closed before the complete reply")
        data.extend(chunk)
    return bytes(data)


def stop(child):
    try:
        child.stdin.close()
        child.wait(timeout=2)
    except (BrokenPipeError, subprocess.TimeoutExpired):
        child.kill()
        child.wait()


class Worker:
    def __init__(self, stack, role):
        if role not in (*RELAYS, "gateway"):
            raise ValueError("Unknown worker role")
        if not os.path.isabs(BINARY):
            raise ValueError("Expected an absolute worker path")
        self.role = role
        self.child = stack.enter_context(subprocess.Popen(
            [BINARY, role], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
        ))
        stack.callback(stop, self.child)
        line = self.read()
        count = 3 if role == "gateway" else 1
        if line[:2] != ["HELLO", role] or len(line) != 3 + count:
            raise RuntimeError(f"Invalid {role} greeting")
        self.port = int(line[2])
        self.pins = line[3:]
        if not 1024 <= self.port <= 65535 or not all(bytes.fromhex(p) for p in self.pins):
            raise RuntimeError(f"Invalid {role} address or identity")

    def read(self):
        deadline = time.monotonic() + TIMEOUT
        data = bytearray()
        while len(data) < 65536:
            remaining = deadline - time.monotonic()
            if remaining <= 0 or not select.select([self.child.stdout], [], [], remaining)[0]:
                break
            chunk = os.read(self.child.stdout.fileno(), 4096)
            if not chunk:
                break
            data.extend(chunk)
            if data.endswith(b"\n"):
                return data.decode("ascii").split()
        raise RuntimeError(f"Missing or oversized {self.role} startup message")

    def route(self, *fields):
        self.child.stdin.write(("ROUTE " + " ".join(map(str, fields)) + "\n").encode("ascii"))
        self.child.stdin.flush()
        if self.read() != ["READY", self.role]:
            raise RuntimeError(f"{self.role} failed to become ready")


class Rejected(Exception):
    """A wire-level SOCKS failure, distinct from a timeout or worker failure."""

    def __init__(self, code):
        super().__init__(f"SOCKS rejected the connection ({code})")
        self.code = code


class Circuit:
    def __init__(self, origin_port, via=None):
        if type(origin_port) is not int or not 1024 <= origin_port <= 65535:
            raise ValueError("Expected a high-numbered local port")
        self.origin_port = origin_port
        self.nodes = {}
        self._resources = ExitStack()
        with ExitStack() as stack:
            for role in (*RELAYS, "gateway"):
                self.nodes[role] = Worker(stack, role)
            servers = [self.nodes[role].pins[0] for role in RELAYS]
            gateway = self.nodes["gateway"]
            if len(set(servers + gateway.pins)) != 6:
                raise RuntimeError("Every endpoint must have a distinct identity")
            self.socks_port = gateway.port
            next_port = origin_port
            for role, pin in reversed(list(zip(RELAYS, gateway.pins))):
                node = self.nodes[role]
                node.route(next_port, pin)
                next_port = via(role, node.port) if via else node.port
            gateway.route(next_port, origin_port, *servers)
            self._resources = stack.pop_all()

    def __enter__(self):
        return self

    def __exit__(self, *_):
        self.close()

    def close(self):
        self._resources.close()

    def running(self):
        return {name: w.child.poll() is None for name, w in self.nodes.items()}

    def pause(self, role="middle"):
        stop(self.nodes[role].child)

    @contextmanager
    def connection(self):
        host = b"atlas-circuit.invalid"
        with socket.create_connection((LOOPBACK, self.socks_port), TIMEOUT) as sock:
            sock.sendall(b"\x05\x01\x00")
            if receive(sock, 2) != b"\x05\x00":
                raise RuntimeError("Invalid local gateway greeting")
            sock.sendall(b"\x05\x01\x00\x03" + bytes([len(host)]) + host + self.origin_port.to_bytes(2, "big"))
            header = receive(sock, 10)
            if header[0] != 5 or header[2:] != b"\x00\x01" + bytes(6):
                raise RuntimeError("Invalid local gateway response")
            if header[1]:
                raise Rejected(header[1])
            yield sock


