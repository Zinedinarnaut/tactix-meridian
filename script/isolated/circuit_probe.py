"""One test-only Atlas bundle, a fresh Chromium process/profile per circuit check."""
from contextlib import contextmanager, ExitStack
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time
from uuid import UUID

import build
import verify


def _stopped(app):
    deadline = time.monotonic() + 12
    while any(verify.service_pids(app, include_helpers=True)):
        if time.monotonic() >= deadline:
            raise RuntimeError("Disposable circuit host did not shut down")
        time.sleep(0.1)


def _probe(app, run_id, origin_port, mode):
    build.validate_circuit_port(origin_port)
    if mode not in ("online", "offline", "bypass"):
        raise ValueError("Expected online, offline or bypass")
    if not app.is_dir():
        raise RuntimeError("Circuit probe is no longer staged")
    _stopped(app)
    with ExitStack() as clean:
        # Refuse to reuse or remove any existing profile. These are the two
        # temporary roots used by the signed test bundle and XPC service.
        for prefix in ("atlas-test-", "atlas-ui-test-"):
            directory = Path(tempfile.gettempdir()) / (prefix + run_id)
            directory.mkdir(mode=0o700)
            clean.callback(shutil.rmtree, directory)
        log = clean.enter_context(tempfile.TemporaryFile(dir=app.parent))
        try:
            result = subprocess.run([app / "Contents/MacOS/Probe", str(origin_port), "0", mode],
                                    cwd=build.ROOT, stdout=log, stderr=subprocess.STDOUT,
                                    stdin=subprocess.DEVNULL, timeout=60)
        finally:
            _stopped(app)
        # Surface only the probe's fixed check names and numeric errors.
        lines = os.pread(log.fileno(), 2**20, 0).decode(errors="replace").splitlines()
        for line in lines:
            if line.startswith(("PASS ", "FAIL ", "fixture Chromium net error ")):
                print(f"CEF {mode} · {line}", flush=True)
        if result.returncode or "RESULT 0 failure(s)" not in lines or any(s.startswith("FAIL ") for s in lines):
            raise RuntimeError(f"Meridian circuit check failed ({mode}, exit {result.returncode})")


@contextmanager
def prepared(socks_port):
    """Yield probe(origin_port, mode) without starting or accessing daily Atlas."""
    build.validate_circuit_port(socks_port)
    old_mask = os.umask(0o077)
    try:
        build.prepare(False)
    finally:
        os.umask(old_mask)
    with tempfile.TemporaryDirectory(dir=build.CACHE) as directory:
        work = Path(directory)
        app = work / "Atlas Circuit Probe.app"
        build.compile_tests(work, False, circuit=True)
        info = build.stage(work, app, "probe", circuit_port=socks_port)
        run_id = str(UUID(info["AtlasTestRun"]))
        if run_id != info["AtlasTestRun"] or info[build.CIRCUIT_PORT] != socks_port:
            raise RuntimeError("Invalid circuit test identity or port")

        def probe(origin_port, mode):
            _probe(app, run_id, origin_port, mode)

        yield probe
