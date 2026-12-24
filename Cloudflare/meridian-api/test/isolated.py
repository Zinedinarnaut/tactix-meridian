"""Exercise the real account service with local, disposable data services."""
from contextlib import ExitStack, contextmanager
import json
import os
from pathlib import Path
import secrets
import socket
import subprocess
import tempfile
import time

HERE = Path(__file__).resolve().parent
CRATE = HERE.parents[2] / "Rust/atlas-accounts"


def ports():
    with ExitStack() as stack:
        sockets = [stack.enter_context(socket.socket()) for _ in range(3)]
        for listener in sockets:
            listener.bind(("127.0.0.1", 0))
        return [listener.getsockname()[1] for listener in sockets]


@contextmanager
def service(args, port, directory):
    with subprocess.Popen(args, cwd=directory, stdout=subprocess.DEVNULL) as process:
        try:
            for _ in range(150):
                if process.poll() is not None:
                    raise RuntimeError(f"{args[0]} failed to start")
                try:
                    with socket.create_connection(("127.0.0.1", port), timeout=0.2):
                        break
                except OSError:
                    time.sleep(0.1)
            else:
                raise TimeoutError(f"{args[0]} did not become ready")
            yield
        finally:
            if process.poll() is None:
                process.terminate()
                try:
                    process.wait(timeout=8)
                except subprocess.TimeoutExpired:
                    process.kill()


def exercise(work):
    db, cache, api = ports()
    password = secrets.token_hex(26)
    pw, sync = work / "pw", work / "sync.key"
    data, config, redis = work / "data.json", work / "accounts.json", work / "redis.conf"
    pw.write_text(password + "\n")
    sync.write_text(secrets.token_hex(32))
    redis.write_text(f'bind 127.0.0.1\nport {cache}\nrequirepass {password}\nsave ""\nappendonly no\n')
    data.write_text(json.dumps({
        "version": 1,
        "postgresURL": f"postgres://tester:{password}@127.0.0.1:{db}/ctos_test_gateway",
        "redisURL": f"redis://default:{password}@127.0.0.1:{cache}/15",
    }))
    config.write_text(json.dumps({
        "version": 1, "enabled": True, "publicOrigin": "https://mock.example.ts.net",
        "listenAddress": f"127.0.0.1:{api}", "allowRegistration": True, "passkeysEnabled": True,
        "dataServicesConfig": str(data), "syncKeyFile": str(sync),
    }))
    subprocess.run(["initdb", "-A", "scram-sha-256", "--no-locale", "-E", "UTF8", "-U", "tester",
                    "-D", work / "pg", "--pwfile", pw], stdout=subprocess.DEVNULL, check=True)
    pw.unlink()
    with ExitStack() as stack:
        stack.enter_context(service(["postgres", "-D", work / "pg", "-k", work,
                                     "-h", "127.0.0.1", "-p", str(db)], db, work))
        stack.enter_context(service(["redis-server", redis], cache, work))
        subprocess.run(["createdb", "-h", "127.0.0.1", "-p", str(db), "-U", "tester", "ctos_test_gateway"],
                       env={"PATH": os.environ["PATH"], "PGPASSWORD": password}, check=True)
        metadata = subprocess.check_output(
            ["cargo", "metadata", "--locked", "--no-deps", "--format-version=1"], cwd=CRATE)
        binary = Path(json.loads(metadata)["target_directory"]) / "debug/atlas-accounts"
        subprocess.run([binary, "--config", data, "init", "--sync-key", sync], check=True)
        subprocess.run(["cargo", "test", "--locked", "--lib", "--", "--ignored", "--test-threads=1"],
                       cwd=CRATE, env=dict(os.environ, CTOS_TEST_DATA_SERVICES_CONFIG=str(data)), check=True)
        stack.enter_context(service([binary, "--config", config, "accounts"], api, work))
        subprocess.run(["node", HERE / "account.js", str(api)], check=True)


if __name__ == "__main__":
    os.umask(0o077)
    subprocess.run(["cargo", "build", "--locked", "--bin", "atlas-accounts"], cwd=CRATE, check=True)
    with tempfile.TemporaryDirectory(prefix="meridian-", dir="/tmp") as folder:
        exercise(Path(folder))
