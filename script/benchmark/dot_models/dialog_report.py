"""Render the four local dialog.py logs as one offline comparison."""
import argparse
from html import escape
import json
from pathlib import Path
from statistics import median

from dialog_cases import CASES


HEAD = """<!doctype html>
<html lang="en"><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'">
<title>Dot · Nemotron conversations</title>
<style>
*{box-sizing:border-box}
body{margin:0;background:#101114;color:#f7f7fa;font:15px/1.5 -apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif;font-variant-numeric:tabular-nums}
main{width:min(966px,92%);margin:auto;padding:28px 0 56px;overflow-wrap:anywhere}
header,article>div:first-child,.bar{display:flex;align-items:center;justify-content:space-between;gap:10px;flex-wrap:wrap}
header{padding-bottom:18px;border-bottom:1px solid #303239}
header b,article:nth-child(2) b{color:#78e6c1}
h1{font-size:clamp(32px,5vw,48px);line-height:1.1;letter-spacing:-.045em;margin:32px 0 10px}
h2{font-size:21px;letter-spacing:-.02em;margin:30px 0 10px}
p,small,footer,dt,header{color:#b3b6bf}
p{margin:0 0 18px}small,footer,dt,header{font-size:13px}
.bar{margin-bottom:14px}
fieldset{margin:0;border:1px solid #303239;border-radius:12px;padding:4px;display:flex}
input{position:absolute;width:1px;height:1px;opacity:0}
label{cursor:pointer;color:#b3b6bf;padding:6px 14px;border-radius:8px;font-size:14px}
input:checked+label{color:white;background:#34363d}
input:focus-visible+label{outline:2px solid #86bcff}
.pair{display:grid;gap:10px;grid-template-columns:repeat(2,minmax(0,1fr))}
.on,main:has(#on:checked) .off{display:none}
main:has(#on:checked) .on{display:grid}
article{border:1px solid #303239;background:#181a1e;border-radius:16px;padding:16px 18px}
article b{color:#86bcff}
dl{display:grid;grid-template-columns:repeat(3,1fr);margin:14px 0 0;gap:6px}
dd{margin:0;font-size:clamp(16px,2vw,21px);font-weight:600;letter-spacing:-.025em}
.insight{border-left:2px solid #78e6c1;padding:0 0 0 14px;margin:22px 0;color:#dee3eb}
.ask{margin:18px 0 10px;padding-left:13px;border-left:2px solid #bca3ff}
.ask small{display:block;color:#bca3ff;font-weight:600}
.reply{white-space:pre-wrap;margin-top:7px}
footer{border-top:1px solid #303239;margin-top:26px;padding-top:15px}
@media(max-width:690px){.pair{grid-template-columns:1fr}article{padding:13px}dt{font-size:12px}}
</style><main>
<header><b>Atlas &nbsp; / &nbsp; Dot</b>Local model comparison</header>
<h1>Conversation test</h1>
<p>Three fictional chats, two turns each. Each model gets its own previous reply and starts fresh for the next chat.</p>
<div class="bar"><strong>Median response times</strong>
<fieldset aria-label="Reasoning">
<input type="radio" name="mode" id="off" checked><label for="off">Reasoning off</label>
<input type="radio" name="mode" id="on"><label for="on">Reasoning on</label>
</fieldset></div>"""


def read(path):
    if not path.exists():
        return {}, {}
    rows = [json.loads(line) for line in path.read_text(encoding="utf-8").splitlines() if line.strip()]
    return (next((r for r in rows if "model" in r), {}),
            {(r["case"], r["turn"]): r for r in rows if "case" in r})


def seconds(ms):
    return "—" if ms is None else f"{ms / 1000:.3f} s"


def summary(meta, rows):
    def timing(field):
        values = [r[field] for r in rows.values() if r.get(field) is not None]
        return seconds(median(values) if values else None)

    device = escape(meta.get("device", "No device data"))
    backend = escape(meta.get("backend", "MLX")) if meta else "—"
    completed = sum(bool(r.get("answer")) for r in rows.values())
    return (f"<small>{completed}/6 replies</small>", f"<small>{device} · {backend}</small><dl>"
            f'<div><dt>First text</dt><dd>{timing("first_ms")}</dd></div>'
            f'<div><dt>Complete</dt><dd>{timing("total_ms")}</dd></div>'
            f'<div><dt>Load once</dt><dd>{seconds(meta.get("load_ms"))}</dd></div></dl>')


def reply(row):
    if not row:
        return "", "<small>Turn not recorded</small>"
    fallback = "Reached the 768-token limit before finishing." if row.get("finish") == "length" else "No complete reply"
    answer = escape(row.get("answer") or fallback)
    return (f'<small>{seconds(row.get("total_ms"))} total</small>',
            f'<div class="reply">{answer}</div>')


def report(directory):
    models = {4: "Nemotron 3 Nano 4B", 9: "Nemotron Nano 9B v2"}
    runs = {mode: {n: read(directory / f"chat{n}{suffix}.jsonl") for n in models}
            for mode, suffix in (("off", ""), ("on", "think"))}

    def pairs(key=None):
        for mode, logs in runs.items():
            yield f'<div class="pair {mode}">'
            for n, (meta, rows) in logs.items():
                detail, content = summary(meta, rows) if key is None else reply(rows.get(key))
                label = models[n] if key is None else f"{n}B"
                yield f"<article><div><b>{label}</b>{detail}</div>{content}</article>"
            yield "</div>"

    yield HEAD
    yield from pairs()
    if all(len(items) == 6 for _, items in runs["off"].values()):
        warm = [seconds(median(r["total_ms"] for r in list(rows.values())[1:]))
                for _, rows in runs["off"].values()]
        yield (f'<p class="insight off">After the first request, the five remaining replies took a median of '
               f'{warm[0]} on 4B and {warm[1]} on 9B with reasoning off.</p>')
    for i, case in enumerate(CASES, 1):
        yield f'<h2>0{i} &nbsp; {escape(case["id"].title())}</h2>'
        for turn, prompt in enumerate(case["turns"], 1):
            yield f'<div class="ask"><small>You · {turn}</small>{escape(prompt)}</div>'
            yield from pairs((case["id"], turn))
    yield """<footer>One attempt per turn. First text excludes hidden reasoning. Total time includes
    generation up to the stop or token limit. Medians use available timings and exclude model loading.
    Both used greedy decoding with a limit of 768 tokens. Missing turns have no timings."""
    if any(logs[9][0].get("gpu_layers") for logs in runs.values()):
        yield """The M4 ran a 4-bit MLX model. The RTX ran an 8-bit GGUF model on Windows through
        a local server shared by both modes. The Windows load time includes starting that server.
        Differences reflect hardware, model generation, compression and runtime as well as size."""
    yield "</footer></main></html>"


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("directory", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    args.output.write_text("\n".join(report(args.directory)), encoding="utf-8")
