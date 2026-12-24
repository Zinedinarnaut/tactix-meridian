"""One NOCA shell per connection. systemd owns the disposable root and cgroup."""
import asyncio
import json
import logging
import os
import socket
import sys

# No provider credentials, manager environment, or user startup files.
os.environ.clear()
os.environ.update(HOME="/work", PATH="/usr/bin:/bin", LANG="C.UTF-8", TMPDIR="/tmp")
logging.disable(logging.CRITICAL)
sys.path[:0] = ["/runtime", "/runtime/terminal_controller", "/packages"]
from services.terminal_service import TerminalService


async def main():
    if os.getuid() == 0 or os.getcwd() != "/work" or os.path.exists("/proc/1"):
        raise RuntimeError("Terminal isolation missing")
    sock = socket.socket(fileno=0)
    sock.setblocking(False)
    reader, writer = await asyncio.open_connection(sock=sock, limit=65536)
    shell = TerminalService()
    try:
        request = asyncio.create_task(reader.readline())
        for _ in range(16):
            line = await asyncio.wait_for(request, 240)
            if not line:
                break
            cmd = json.loads(line)
            if type(cmd) is not str or not cmd.strip() or len(cmd.encode()) > 8192 or "\0" in cmd:
                break
            request = asyncio.create_task(reader.readline())
            task = asyncio.create_task(shell.run_command(cmd, timeout=12))
            done, _ = await asyncio.wait([request, task], timeout=16, return_when=asyncio.FIRST_COMPLETED)
            if request in done or task not in done:
                task.cancel()
                break
            result = task.result()
            output = (result.output or result.error or "").encode("utf-8", "replace")
            text = output[:6000].decode("utf-8", "ignore")
            if len(output) > 6000:
                text += "\n[output truncated]"
            ok = bool(result.success and result.return_code == 0)
            response = dict(success=ok, return_code=result.return_code, output=text,
                            working_directory=str(result.working_directory or "/work")[:512])
            writer.write(json.dumps(response, ensure_ascii=False).encode() + b"\n")
            await writer.drain()
            if result.return_code is None or (result.error or "").startswith("Command timed out"):
                break
    finally:
        shell._close_session()
        writer.close()


if __name__ == "__main__":
    asyncio.run(main())
