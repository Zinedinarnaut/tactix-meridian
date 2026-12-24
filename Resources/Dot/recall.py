"""Local-only Mem0 retrieval for one Meridian process. Only vectors cross stdin."""
import contextlib
import json
import math
import os
from pathlib import Path
import select
import signal
import subprocess
import sys
import tempfile
import time
import uuid

DIM = 512
MAX_INPUT = 750_000
ROOT = Path(sys.prefix).parent
BIN = ROOT / "pgsql" / "bin"


@contextlib.contextmanager
def database():
    # A unique private Unix socket and a fresh cluster for every worker. No
    # persistent DB, existing PostgreSQL server or shared login is involved.
    os.umask(0o077)
    with tempfile.TemporaryDirectory(prefix="atlas-recall-", dir="/tmp") as directory:
        os.environ.update(HOME=directory, MEM0_DIR=directory, MEM0_TELEMETRY="false",
                          DO_NOT_TRACK="1", PGCONNECT_TIMEOUT="2", LC_ALL="C")
        data = str(Path(directory) / "data")
        quiet = dict(stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, stdin=subprocess.DEVNULL)
        subprocess.run([BIN / "initdb", "-D", data, "-E", "UTF8", "--no-locale",
                        "--auth-local=peer", "--auth-host=reject", "--no-sync"], **quiet,
                       check=True, timeout=10)
        server = subprocess.Popen([BIN / "postgres", "-D", data, "-h", "", "-k", directory,
                                   "-c", "unix_socket_permissions=0700", "-c", "shared_buffers=4MB",
                                   "-c", "max_connections=8", "-c", "jit=off",
                                   "-c", "statement_timeout=1000", "-c", "log_statement=none"], **quiet)
        try:
            from mem0.vector_stores.pgvector import PGVector
            from psycopg.conninfo import make_conninfo
            from psycopg_pool import ConnectionPool

            class Scratch(PGVector):
                # Keep one pinned connection. Temp relations avoid WAL, and
                # every request starts and ends with an empty table.
                def create_col(self, *args, **kwargs):
                    with self._get_cursor(commit=True) as cur:
                        cur.execute("CREATE EXTENSION IF NOT EXISTS vector")
                        cur.execute("CREATE TEMP TABLE recall (id uuid PRIMARY KEY, vector vector(512), payload jsonb)")

            if server.poll() is not None:
                raise RuntimeError("Local database exited")
            info = make_conninfo(host=directory, dbname="postgres", sslmode="disable")
            with ConnectionPool(conninfo=info, min_size=1, max_size=1,
                                timeout=2, max_lifetime=3600, open=False) as pool:
                db = Scratch("postgres", "recall", DIM, None, None, None, None,
                             False, False, connection_pool=pool)
                yield db
        finally:
            signal.signal(signal.SIGTERM, signal.SIG_IGN)
            if server.poll() is None:
                server.send_signal(signal.SIGINT)
                try:
                    server.wait(timeout=4)
                except subprocess.TimeoutExpired:
                    server.send_signal(signal.SIGQUIT)
                    server.wait(timeout=3)


def rank(db, item):
    from mem0.utils.scoring import score_and_rank
    vectors, boosts = item["vectors"], item["weights"]
    if not 2 <= len(vectors) <= 51 or len(boosts) != len(vectors) - 1:
        raise ValueError("Invalid batch")
    if any(len(row) != DIM or not all(math.isfinite(x) and abs(x) <= 1 for x in row)
           or not any(row) for row in vectors):
        raise ValueError("Invalid vector")
    if any(not math.isfinite(b) or not 0 <= b <= 1 for b in boosts):
        raise ValueError("Invalid weight")
    keys = [str(uuid.uuid4()) for _ in boosts]
    # Keys have no relation to saved memory IDs or profile IDs.
    db.insert(vectors[1:], payloads=[{} for _ in keys], ids=keys)
    try:
        found = db.search(query="", vectors=vectors[0], top_k=len(keys))
        semantic = [dict(id=r.id, score=r.score) for r in found]
        lexical = {k: score for k, score in zip(keys, boosts) if score}
        ranked = score_and_rank(semantic, lexical, {}, threshold=0, top_k=len(keys), explain=True)
        # Ignore weak semantic neighbours unless there is an independent term match.
        return [keys.index(r["id"]) for r in ranked if r["id"] in lexical
                or r["score_details"]["semantic_score"] >= 0.62][:3]
    finally:
        with db.connection_pool.connection() as conn:
            conn.execute("TRUNCATE pg_temp.recall")


def main():
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
    with database() as db:
        # Load the extension and scoring code before Meridian starts its turn timer.
        unit = [1.0] + [0.0] * (DIM - 1)
        if rank(db, {"vectors": [unit, unit], "weights": [0.0]}) != [0]:
            raise RuntimeError("Local rank self-check failed")
        print("ready", flush=True)
        deadline = time.monotonic() + 1800
        while time.monotonic() < deadline and select.select([sys.stdin], [], [], 180)[0]:
            line = sys.stdin.buffer.readline(MAX_INPUT + 1)
            if not line or len(line) > MAX_INPUT or not line.endswith(b"\n"):
                break
            print(json.dumps(rank(db, json.loads(line))), flush=True)
            del line


if __name__ == "__main__":
    main()
