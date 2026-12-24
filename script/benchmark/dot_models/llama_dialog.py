"""Local NVIDIA Nemotron Nano 9B v2 GGUF trial. Requires an existing llama.cpp Vulkan build."""
import argparse
from contextlib import closing, contextmanager
from http.client import HTTPConnection, HTTPException
import json
from pathlib import Path
import re
import secrets
import socket
import subprocess
import tempfile
import threading
import time
import unicodedata

from dialog_cases import CASES, SYSTEM


HOST = "127.0.0.1"
GPU = re.compile(r"^\s*(Vulkan\d+):\s*([^\n]*?RTX\s+5060\s+Ti)\b", re.M | re.I)
OFFLOAD = re.compile(r"offloaded\s+(\d+)\s*/\s*(\d+)\s+layers to GPU", re.I)
START_LIMIT = 180
TURN_LIMIT = 150


def template(history, thinking):
    """Serialize alternating turns using v2's native special-token template."""
    chunks = ["<SPECIAL_10>System\n" + SYSTEM + "\n"]
    for i, message in enumerate(history):
        if "<SPECIAL_" in message:
            raise ValueError("Chat messages cannot contain special token markers.")
        if i % 2:
            chunks.append("<SPECIAL_11>Assistant\n" + message.strip() + "\n<SPECIAL_12>\n")
        else:
            chunks.append("<SPECIAL_11>User\n" + message.strip() + "\n")
    chunks.append("<SPECIAL_11>Assistant\n" + ("<think>\n" if thinking else "<think></think>"))
    return "".join(chunks)


class Engine:
    def __init__(self, port, token):
        self.port = port
        self.auth = {"Authorization": "Bearer " + token, "Content-Type": "application/json"}

    def ready(self):
        try:
            with closing(HTTPConnection(HOST, self.port, timeout=2)) as conn:
                conn.request("GET", "/health", headers=self.auth)
                return conn.getresponse().status == 200
        except (OSError, HTTPException):
            return False

    def ask(self, history, thinking):
        started = time.monotonic()
        payload = dict(prompt=template(history, thinking), temperature=0, n_predict=768,
                       stream=True, cache_prompt=False, return_tokens=True,
                       stop=["<SPECIAL_11>", "<SPECIAL_12>"])
        with closing(HTTPConnection(HOST, self.port, timeout=TURN_LIMIT)) as conn:
            conn.request("POST", "/completion", json.dumps(payload), self.auth)
            response = conn.getresponse()
            if response.status != 200:
                raise RuntimeError(f"Local generation returned HTTP {response.status}.")
            return read_stream(response, started, thinking)


def read_stream(response, started, thinking):
    first, text = None, ""
    for raw in response:
        if time.monotonic() - started > TURN_LIMIT:
            raise TimeoutError("The local reply exceeded the time limit.")
        if not raw.startswith(b"data:") or raw[5:].strip() == b"[DONE]":
            continue
        event = json.loads(raw[5:])
        if "error" in event:
            raise RuntimeError("Local generation failed.")
        text += event.get("content", "")
        if not thinking and "<think>" in text:
            thinking = True
            first = None
        if thinking:
            if "</think>" in text:
                text = text.partition("</think>")[2]
                thinking = False
            elif not event.get("stop"):
                continue
            else:
                text = ""
        if first is None and text.strip():
            first = time.monotonic()
        if event.get("stop"):
            duration = time.monotonic() - started
            stop = event.get("stop_type")
            finish = "length" if event.get("stopped_limit") or stop == "limit" else "stop"
            answer = text.strip() if finish == "stop" and not thinking else ""
            answer = "".join(c for c in answer if c in "\n\t" or unicodedata.category(c) != "Cc")
            return dict(answer=answer, first_ms=round(1000*(first-started)) if first else None,
                        total_ms=round(duration*1000), finish=finish, peak_gb=None,
                        tokens=event.get("tokens_predicted"),
                        decode_tps=event.get("timings", {}).get("predicted_per_second"))
    raise RuntimeError("Local generation ended without a completion event.")


@contextmanager
def local_server(server, model, output):
    """Run one owned, token-protected loopback process and verify GPU offload."""
    server, model = Path(server).resolve(strict=True), Path(model).resolve(strict=True)
    listed = subprocess.run([str(server), "--list-devices"], stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT, timeout=45, check=True)
    devices = listed.stdout.decode("utf-8", errors="replace")
    match = GPU.search(devices)
    if not match:
        raise RuntimeError("The Vulkan runtime could not find an RTX 5060 Ti. Check the NVIDIA driver.")
    device, name = match.groups()
    with socket.socket() as probe:
        probe.bind((HOST, 0))
        port = probe.getsockname()[1]
    token = secrets.token_hex(32)
    engine = Engine(port, token)
    with tempfile.TemporaryDirectory() as temporary:
        auth = Path(temporary, "key")
        auth.write_text(token, encoding="ascii")
        # b13562 emits the layer count at trace (4), above its default level (3).
        args = [str(server), "--model", str(model), "--device", device, "-ngl", "99",
                "--verbosity", "4", "--log-colors", "off",
                "-c", "4096", "-np", "1", "--host", HOST, "--port", str(port),
                "--api-key-file", str(auth)]
        started = time.monotonic()
        print(f"Loading Nemotron Nano 9B v2 on {name}...", flush=True)
        proc = subprocess.Popen(args, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                stdin=subprocess.DEVNULL, cwd=server.parent)
        layers = []
        initialized = threading.Event()

        def drain():
            # Retain initialization diagnostics only. Do not log any conversations.
            with (output / "startup.log").open("w", encoding="utf-8") as log:
                for line in proc.stdout:
                    if not initialized.is_set():
                        text = line.decode("utf-8", errors="replace")
                        log.write(text.replace(token, "[redacted]"))
                        log.flush()
                        match = OFFLOAD.search(text)
                        if match and not layers:
                            layers.extend(map(int, match.groups()))

        reader = threading.Thread(target=drain, daemon=True)
        reader.start()
        try:
            next_status = 10
            while proc.poll() is None and time.monotonic() - started < START_LIMIT:
                ready = engine.ready()
                if ready and len(layers) == 2:
                    initialized.set()
                    break
                elapsed = time.monotonic() - started
                if elapsed >= next_status:
                    print(f"  {elapsed:.0f}s   Server ready {ready}   GPU layers {layers or 'pending'}", flush=True)
                    next_status += 15
                time.sleep(.3)
            else:
                raise RuntimeError("Could not verify local GPU startup. See startup.log.")
            if layers[0] == 0 or layers[0] < layers[1]:
                raise RuntimeError(f"Only {layers[0]} of {layers[1]} layers reached the GPU.")
            print(f"GPU offload verified for {layers[0]} layers.", flush=True)
            yield engine, dict(device=name, gpu_layers=layers[0], backend="llama.cpp Vulkan",
                               load_ms=round(1000*(time.monotonic()-started)))
        finally:
            if proc.poll() is None:
                proc.terminate()
                try:
                    proc.wait(timeout=8)
                except subprocess.TimeoutExpired:
                    proc.kill()
                    proc.wait(timeout=8)
            reader.join(timeout=2)
            proc.stdout.close()


def benchmark(engine, metadata, output, thinking):
    path = output / ("chat9think.jsonl" if thinking else "chat9.jsonl")
    print("Reasoning " + ("on" if thinking else "off"), flush=True)
    with path.open("w", encoding="utf-8") as log:
        print(json.dumps(dict(model="Nemotron Nano 9B v2", thinking=thinking, **metadata)), file=log)
        for case in CASES:
            history = []
            for index, prompt in enumerate(case["turns"], 1):
                history.append(prompt)
                result = engine.ask(history, thinking)
                print(json.dumps(dict(case=case["id"], turn=index, **result)), file=log, flush=True)
                print(f'  {case["id"]} {index}   {result["total_ms"]/1000:.2f} s', flush=True)
                if not result["answer"]:
                    break
                history.append(result["answer"])


def interactive(engine):
    print("Local chat. Type /clear to start over or press Return on a blank line to exit.")
    history = []
    while True:
        try:
            question = input("\nYou > ").strip()
        except EOFError:
            return
        if not question:
            return
        if question == "/clear":
            history.clear()
            continue
        if "<SPECIAL_" in question or len(question.encode()) > 1800:
            print("Try a short question without special token markers.")
            continue
        while history and sum(len(s.encode()) for s in history + [question]) > 2600:
            history = history[2:]
        result = engine.ask(history + [question], False)
        print("\n" + (result["answer"] or "No complete answer."))
        if result["answer"]:
            history.extend([question, result["answer"]])


def run(server, model, output, chat=False, notify=None):
    output = Path(output)
    output.mkdir(parents=True, exist_ok=True)
    with local_server(server, model, output) as (engine, metadata):
        for thinking in (False, True):
            benchmark(engine, metadata, output, thinking)
        if notify:
            notify(output)
        if chat:
            interactive(engine)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--server", type=Path, required=True)
    parser.add_argument("--model", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--chat", action="store_true")
    run(**vars(parser.parse_args()))
