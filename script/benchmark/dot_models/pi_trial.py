"""Run one synthetic task via the installed NOCA code and ephemeral terminal.

Transport only the synthetic messages/schema over stdin/stdout. No API key,
production socket, user prompt, account or profile is needed.
"""
import argparse
import asyncio
from contextlib import redirect_stdout
from functools import partial
import json
import os
from pathlib import Path
import re
import sys
import tempfile
import time
from unittest.mock import patch
from uuid import uuid4


async def trial(index, wire):
    from benchmark import TRIALS
    import httpx2
    import planner

    prompt, expected = TRIALS[index]

    async def request(req):
        body = json.loads(req.content)
        spec = body["response_format"]["json_schema"]["schema"]
        packet = dict(messages=body["messages"], schema=spec)
        # Never relay request headers or allow bidirectional commands outside NOCA.
        print(json.dumps(packet), file=wire, flush=True)
        line = await reader.readline()
        if not line:
            raise RuntimeError("Local model disconnected")
        reply = json.loads(line)
        action = reply["action"]
        if not isinstance(action, dict) or set(action) != {"call"}:
            raise ValueError("Malformed action")
        content = json.dumps(action)
        return httpx2.Response(200, json={
            "id": "local-" + uuid4().hex, "object":"chat.completion", "model":"nemotron-local",
            "created":int(time.time()),
            "choices":[dict(index=0, message=dict(role="assistant", content=content), finish_reason="stop")],
            "usage":dict(prompt_tokens=reply["prompt_tokens"], completion_tokens=reply["tokens"],
                         total_tokens=reply["prompt_tokens"]+reply["tokens"])})

    reader = asyncio.StreamReader(limit=65536)
    loop = asyncio.get_running_loop()
    transport, _ = await loop.connect_read_pipe(lambda: asyncio.StreamReaderProtocol(reader), sys.stdin.buffer)
    started = time.monotonic()
    try:
        with tempfile.TemporaryDirectory(prefix="atlas-mlx-eval-") as tmp:
            os.environ["CREDENTIALS_DIRECTORY"] = tmp
            Path(tmp, "groq").write_text("synthetic-non-secret-placeholder")
            # Replace the HTTP transport only. NOCA still validates calls, resolves
            # dependencies, checks observation IDs and executes real terminal steps.
            adapter = partial(planner.executor.configured_model, transport=httpx2.MockTransport(request))
            with patch.object(planner.executor, "configured_model", adapter), patch.object(planner.pacer, "wait"):
                async with asyncio.timeout(230):
                    ok, result, metrics = await planner.run(prompt)
        answer = result.lower().replace(",", "")
        checked = bool(ok and re.search(r"\b" + re.escape(expected) + r"\b", answer))
        if index == 2:
            checked = checked and bool(re.search(r"\b3\b", answer))
        if index == 3:
            checked = checked and metrics["steps"] >= 2 and metrics["verified"] >= 2
        print(json.dumps(dict(trial=index, passed=checked, elapsed_ms=round((time.monotonic()-started)*1000),
                              **metrics)), file=sys.stderr, flush=True)
        return checked
    finally:
        transport.close()


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("trial", choices=range(4), type=int)
    args = parser.parse_args()
    if os.getuid() == 0 or os.environ.get("CREDENTIALS_DIRECTORY"):
        raise SystemExit("Use an unprivileged test worker without credentials")
    os.chdir("/opt/atlas-noca")
    sys.path[:0] = ["/opt/atlas-noca", str(Path(__file__).resolve().parent)]
    with redirect_stdout(sys.stderr):
        success = asyncio.run(trial(args.trial, sys.__stdout__))
    raise SystemExit(0 if success else 1)
