"""Live private broker benchmark using only synthetic tasks and disposable owners."""
import argparse
import json
import re
import secrets
import socket
import time

OWNER = secrets.token_hex(32)
SOCKET = "/run/atlas-dot-agent.sock"
TRIALS = [
    ("Use the isolated terminal to calculate 37 times 59 in Python. Check the printed result. Return the exact number in digits.", "2183"),
    ("Create scores.csv in the temporary directory with one integer per line: 42, 11, 9, 15, 60. Read it back using Python and compute the total. Verify five rows. Return the total in digits.", "137"),
    ("In the temporary terminal workspace create a text file containing the words apricot lime lime lime. Verify the most frequent word and return it with its count in digits.", "lime"),
    ("Plan two separate dependent steps, each using the terminal. In step 1 write the integers 17, 23, 29 on separate lines in /work/input.txt and verify all three rows. In step 2 read the existing file using Python, multiply the numbers, verify the result and return the product in digits.", "11339"),
]


def call(op, owner=OWNER, **data):
    with socket.socket(socket.AF_UNIX) as s:
        s.settimeout(5)
        s.connect(SOCKET)
        s.sendall(json.dumps(dict(op=op, owner=owner, **data)).encode()+b"\n")
        with s.makefile("rb") as r:
            return json.loads(r.readline(75000))


def run(index, cancel):
    prompt, expected = TRIALS[index]
    started = time.monotonic()
    job = call("start", task=prompt)
    accepted_ms = round((time.monotonic() - started) * 1000)
    assert job.get("status") == "queued", job.get("error")
    job_id = job["id"]
    assert call("status", secrets.token_hex(32), id=job_id) == {"error":"missing"}
    if cancel:
        assert call("cancel", id=job_id)["status"] == "cancelled"
    while time.monotonic()-started < 255:
        result = call("status", id=job_id)
        if result.get("status") not in ("queued", "running"):
            break
        time.sleep(0.20)
    ok = result["status"] == ("cancelled" if cancel else "succeeded")
    if not cancel:
        answer = result.get("output","").lower().replace(",","")
        ok = ok and bool(re.search(r"\b" + re.escape(expected) + r"\b", answer))
        if index == 2:
            ok = ok and bool(re.search(r"\b3\b", answer))
    print(json.dumps(dict(trial=index, status=result["status"], passed=ok,
                          accepted_ms=accepted_ms, cancel=cancel,
                          elapsed_ms=round((time.monotonic()-started)*1000))), flush=True)
    return ok


if __name__ == '__main__':
    parser=argparse.ArgumentParser()
    parser.add_argument("index", type=int, choices=range(len(TRIALS)))
    parser.add_argument("--cancel",action="store_true")
    args=parser.parse_args()
    raise SystemExit(0 if run(args.index,args.cancel) else 1)
