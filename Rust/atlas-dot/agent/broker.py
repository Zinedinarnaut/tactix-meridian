"""Ephemeral, single-flight Dot agent queue. No browser or account state."""
import asyncio
import importlib
from dataclasses import dataclass, field
import json
import logging
from pathlib import Path
import re
import socket
import sys
import time
from uuid import uuid4

TTL = 300
TIMEOUT = 230


@dataclass
class Job:
    owner: str
    id: str = field(default_factory=lambda: str(uuid4()))
    status: str = "queued"
    output: str = ""
    finished: float = 0
    worker: asyncio.Task | None = None

    def receipt(self):
        return {"id": self.id, "status": self.status, "output": self.output}


class Queue:
    def __init__(self, run):
        self.run = run
        self.jobs = {}

    def expire(self):
        for key, job in list(self.jobs.items()):
            if job.finished and job.worker.done() and time.monotonic() - job.finished >= TTL:
                del self.jobs[key]

    def dispatch(self, packet):
        self.expire()
        if not isinstance(packet, dict):
            return {"error": "invalid"}
        op, owner = packet.get("op"), packet.get("owner")
        if not isinstance(owner, str) or not re.fullmatch("[a-f0-9]{64}", owner):
            return {"error": "invalid"}
        if op == "start" and set(packet) == {"op", "owner", "task"}:
            task = packet["task"]
            if (not isinstance(task, str) or not task.strip() or len(task.encode()) > 3000
                    or re.search(r"[\x00-\x08\x0b\x0c\x0e-\x1f\x7f-\x9f]", task)):
                return {"error": "invalid"}
            if len(self.jobs) >= 32 or any(not job.worker.done() for job in self.jobs.values()):
                return {"error": "busy"}
            job = Job(owner)
            self.jobs[job.id] = job
            job.worker = asyncio.create_task(self.execute(job, task))
            return job.receipt()
        if op not in ("status", "cancel") or set(packet) != {"op", "owner", "id"} \
                or not isinstance(packet["id"], str):
            return {"error": "invalid"}
        job = self.jobs.get(packet["id"])
        if not job or job.owner != owner:
            return {"error": "missing"}
        if op == "cancel" and not job.finished:
            job.status = "cancelled"
            job.finished = time.monotonic()
            job.worker.cancel()
        return job.receipt()

    async def execute(self, job, prompt):
        job.status = "running"
        started = time.monotonic()
        try:
            async with asyncio.timeout(TIMEOUT):
                success, output, metrics = await self.run(prompt)
            if job.status != "cancelled":
                job.status = "succeeded" if success else "failed"
                text = output.encode("utf-8", "replace")
                job.output = output if len(text) <= 12000 else text[:11970].decode("utf-8", "ignore") + "\n[truncated]"
            print(json.dumps(dict(metrics, ms=round((time.monotonic()-started)*1000),
                                  status=job.status)), flush=True)
        except asyncio.CancelledError:
            job.status = "cancelled"
            raise
        except Exception as exc:
            if job.status == "cancelled":
                return
            print("agent failure", type(exc).__name__, flush=True)
            job.status = "failed"
            job.output = ("The agent reached its time limit." if isinstance(exc, TimeoutError)
                          else "The agent could not finish. Check model availability or try again later.")
        finally:
            job.finished = time.monotonic()

    async def handle(self, reader, writer):
        pending = None
        try:
            line = await asyncio.wait_for(reader.readline(), 2)
            if not line.endswith(b"\n") or reader.at_eof():
                return
            packet = json.loads(line)
            response = self.dispatch(packet)
            if response.get("status") == "queued" and packet.get("op") == "start":
                pending = response["id"]
            writer.write(json.dumps(response, ensure_ascii=False).encode() + b"\n")
            await asyncio.wait_for(writer.drain(), 2)
        except (ValueError, RecursionError, OSError, TimeoutError):
            if pending:
                job = self.jobs[pending]
                self.dispatch(dict(op="cancel", owner=job.owner, id=pending))
        finally:
            writer.close()


async def main():
    logging.disable(logging.CRITICAL)
    sys.path.insert(0, str(Path(__file__).resolve().parent))
    # Accept requests during cold start. Never block the API on model imports.
    loading = asyncio.create_task(asyncio.to_thread(importlib.import_module, "planner"))

    async def run(prompt):
        module = await asyncio.shield(loading)
        return await module.run(prompt)

    queue = Queue(run)
    sock = socket.socket(fileno=3)
    if sock.family != socket.AF_UNIX:
        raise RuntimeError("Expected private socket")
    server = await asyncio.start_unix_server(queue.handle, sock=sock, limit=20000)
    async with server:
        await loading
        print("Dot planner ready", flush=True)
        while True:
            await asyncio.sleep(15)
            queue.expire()


if __name__ == "__main__":
    asyncio.run(main())
