"""Smoke tests and timings from the isolated test client. No account or model."""
import json
import socket
import statistics
import time


def trial():
    with socket.socket(socket.AF_UNIX) as s:
        s.settimeout(24)
        start = time.monotonic()
        s.connect("/run/atlas-noca-terminal.sock")
        with s.makefile("rb") as stream:
            def run(cmd):
                s.sendall(json.dumps(cmd).encode()+b"\n")
                r = json.loads(stream.readline(65536))
                assert r['success'] and r['return_code'] == 0
                return r['output'].strip()
            assert run("printf ready") == "ready"
            launched = time.monotonic()
            assert run("test ! -e check.txt && printf '43\\n17\\n' > check.txt && sort -n check.txt") == "17\n43"
            assert run("python3 -c 'print(sum(map(int,open(\"check.txt\"))))'") == "60"
            done = time.monotonic()
            assert run("""python3 - <<'CHECK'
import os,socket
assert os.getuid() != 0 and os.getcwd() == '/work'
assert not any(os.path.exists(p) for p in ('/proc/1','/etc/atlas-dot','/opt','/home','/run/credentials','/var/lib/atlas-dot','/run/atlas-dot-agent.sock'))
assert not any('KEY' in k or 'CREDENTIAL' in k or 'TOKEN' in k for k in os.environ)
try: socket.socket(socket.AF_INET,socket.SOCK_STREAM)
except OSError: print('isolated')
else: raise SystemExit(1)
CHECK""") == 'isolated'
            return [round(1000*(launched-start),1),round(1000*(done-launched),1)]


if __name__ == '__main__':
    samples=[trial() for _ in range(5)]
    print(json.dumps(dict(samples_ms=samples,medians_ms=list(map(statistics.median, zip(*samples))))))
