"""End-to-end test on isolated loopback-only PostgreSQL 18, Redis and Atlas.
Run as an unprivileged user from an Atlas deployment source checkout with ./rbos.
This test never reads the existing API configuration or connects to its database.
"""
import contextlib
import datetime
import http.client
import json
import os
from pathlib import Path
import secrets
import socket
import subprocess
import tempfile
import time

PG = Path("/usr/lib/postgresql/18/bin")
DAY = 86400
HOST = "atlas.example.org"


def choose_ports():
    with contextlib.ExitStack() as stack:
        ports = []
        for _ in range(3):
            sock = stack.enter_context(socket.socket())
            sock.bind(("127.0.0.1", 0))
            ports.append(sock.getsockname()[1])
        return ports


@contextlib.contextmanager
def service(command, port, cwd):
    with subprocess.Popen(command, cwd=cwd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL) as proc:
        try:
            for _ in range(150):
                if proc.poll() is not None:
                    raise RuntimeError(f"{Path(command[0]).name} failed to start")
                try:
                    with socket.create_connection(("127.0.0.1", port), timeout=.2):
                        break
                except OSError:
                    time.sleep(.1)
            else:
                raise RuntimeError("Fixture startup timeout")
            yield
        finally:
            proc.terminate()
            proc.wait(timeout=15)


def exercise(work):
    db_port, redis_port, api_port = choose_ports()
    password = secrets.token_hex(24)
    password_file = work / "init"
    password_file.write_text(password + "\n")
    subprocess.run([PG / "initdb", "-D", work / "pg", "--no-sync", "--auth=scram-sha-256",
                    "-U", "fixture", "--pwfile", password_file], stdout=subprocess.DEVNULL, check=True)
    password_file.unlink()
    (work / "redis.conf").write_text(f'bind 127.0.0.1\nport {redis_port}\nrequirepass {password}\nsave ""\nappendonly no\n')
    (work / "data.json").write_text(json.dumps(dict(version=1,
        postgresURL=f"postgres://fixture:{password}@127.0.0.1:{db_port}/postgres",
        redisURL=f"redis://default:{password}@127.0.0.1:{redis_port}/0")))
    (work / "service.json").write_text(json.dumps(dict(version=1, enabled=True,
        listenAddress=f"127.0.0.1:{api_port}", publicOrigin=f"https://{HOST}",
        dataServicesConfig=str(work / "data.json"), allowRegistration=True)))

    def sql(query):
        return subprocess.check_output([PG / "psql", "-XAt", "-v", "ON_ERROR_STOP=1", "-h", "127.0.0.1",
            "-p", str(db_port), "-U", "fixture", "-d", "postgres", "-c", query],
            env={"PGPASSWORD": password}, text=True)

    def request(path, body, expected=200):
        conn = http.client.HTTPConnection("127.0.0.1", api_port, timeout=15)
        try:
            conn.request("POST", "/v1/browser/auth/" + path, json.dumps(body),
                         {"Host": HOST, "Content-Type": "application/json"})
            response = conn.getresponse()
            assert response.status == expected, (path, response.status, expected)
            return json.loads(response.read())["session"] if expected == 200 else None
        finally:
            conn.close()

    def check_session(session, expected=200):
        conn = http.client.HTTPConnection("127.0.0.1", api_port, timeout=15)
        try:
            conn.request("GET", "/v1/browser/auth/me", headers={
                "Host": HOST, "Authorization": "Bearer " + session["accessToken"]})
            response = conn.getresponse()
            assert response.status == expected, ("me", response.status, expected)
            if expected == 200:
                assert json.loads(response.read())["session"]["id"] == session["id"]
        finally:
            conn.close()

    with contextlib.ExitStack() as stack:
        stack.enter_context(service([PG / "postgres", "-D", work / "pg", "-k", work,
                                     "-h", "127.0.0.1", "-p", str(db_port)], db_port, work))
        stack.enter_context(service(["redis-server", work / "redis.conf"], redis_port, work))
        sql(Path("Services/Roblox/src/auth_schema.sql").read_text())
        stack.enter_context(service([Path("rbos").resolve(), "--config", work / "service.json", "accounts"], api_port, work))
        identity = {"username": "atlas_fixture", "password": secrets.token_hex(22)}
        initial = request("register", identity)
        check_session(initial)
        def seconds(value):
            return datetime.datetime.fromisoformat(value.replace("Z", "+00:00")).timestamp() - time.time()
        assert abs(seconds(initial["accessExpiresAt"]) - 600) < 10
        assert abs(seconds(initial["refreshExpiresAt"]) - 90 * DAY) < 10
        # Existing, unexpired 30-day session, 15 days into its lifetime.
        sql(f"UPDATE auth.sessions SET created_at=created_at-{15*DAY},refresh_expires_at=created_at+{15*DAY};"
            "UPDATE auth.refresh_tokens SET expires_at=(SELECT refresh_expires_at FROM auth.sessions)")
        old = {"refreshToken": initial["refreshToken"]}
        first = request("refresh", old)
        check_session(initial, 401)
        check_session(first)
        assert first["id"] == initial["id"] and first["refreshToken"] != initial["refreshToken"]
        assert abs(seconds(first["refreshExpiresAt"]) - 90 * DAY) < 10
        sql(f"UPDATE auth.sessions SET created_at=created_at-{155*DAY}")
        final = request("refresh", {"refreshToken": first["refreshToken"]})
        check_session(final)
        assert abs(seconds(final["refreshExpiresAt"]) - 10 * DAY) < 10
        request("refresh", old, 401)
        check_session(final, 401)
        request("refresh", {"refreshToken": final["refreshToken"]}, 401)
        second = request("login", identity)
        request("logout", {"refreshToken": second["refreshToken"]}, 204)
        check_session(second, 401)
        request("refresh", {"refreshToken": second["refreshToken"]}, 401)
        expired = request("login", identity)
        sql("UPDATE auth.sessions SET access_expires_at=0,refresh_expires_at=0 WHERE revoked_at IS NULL")
        request("refresh", {"refreshToken": expired["refreshToken"]}, 401)
        capped = request("login", identity)
        sql(f"UPDATE auth.sessions SET created_at=created_at-{181*DAY} WHERE revoked_at IS NULL")
        request("refresh", {"refreshToken": capped["refreshToken"]}, 401)
        assert sql("SELECT COUNT(*) FROM auth.users").strip() == "1"
        print("PASS isolated registration, access lifetime, legacy upgrade, absolute cap, replay revocation, login and logout")


if __name__ == "__main__":
    os.umask(0o077)
    with tempfile.TemporaryDirectory(prefix="atlas-session-test-") as directory:
        exercise(Path(directory))
