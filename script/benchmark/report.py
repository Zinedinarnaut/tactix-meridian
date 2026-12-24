#!/usr/bin/env python3
"""Turn a paired Mac benchmark run into one offline HTML report."""
import argparse
import base64
import csv
import html
import json
import math
from pathlib import Path
import re
import statistics
import struct

# Each metric has its own unit and scale. Skip measurements unavailable on
# either side of a pair, including numeric placeholders such as NaN.
GROUPS = [
    ("Startup and page loading", [
        ("startup_ms", "Browser startup", "From asking macOS to launch the browser to the first contentful paint of the local test page. This includes the first navigation."),
        ("fresh_fcp_ms", "First visible content", "Time from opening the uncached gallery to the first paint of text or images. The browser has already shown a small welcome page."),
        ("fresh_load_ms", "First page load", "From navigation until the page’s load event finishes in a fresh browser profile."),
        ("cached_fcp_ms", "Repeat visit · first content", "From navigation to first contentful paint. Each launch uses the median of three visits with all images cached."),
        ("cached_load_ms", "Repeat visit · page load", "From navigation until the load event finishes, which can happen before the first paint. Each launch uses the median of three visits with all images cached."),
    ]),
    ("Web apps and graphics", [
        ("js_ms", "JavaScript processing", "Time to filter, sort and group a catalog of 24,000 products six times."),
        ("json_ms", "JSON processing", "Time to parse, edit and convert 8,000 records back to JSON three times."),
        ("dom_ms", "Page updates and layout", "Time to build 320 catalog rows, update them twice and force the browser to recalculate their layout."),
        ("canvas_ms", "2D canvas", "Time to draw 48 small charts on a 900 × 432 canvas and read back its pixels."),
    ]),
    ("Scrolling and tabs", [
        ("scroll_p95_ms", "Scrolling · 95th percentile", "The test scrolls 64 pixels at a time. At least 95% of the 60 measured animation callback intervals were this short or shorter in each run. The display may present frames at a different rate."),
        ("scroll_slow_pct", "Scrolling · intervals over 25 ms", "Share of 60 animation callback intervals longer than 25 ms during scripted scrolling. Differences are in percentage points."),
        ("tab_open_ms", "Open a link in a new tab", "From a scripted window.open call to the first contentful paint in the new tab. The linked page uses cached images. Opening an empty tab with ⌘T is a different action."),
        ("tab_return_ms", "Return to an existing tab", "From closing the child tab to the first animation callback in the original page. This measures one way to return to a live tab."),
    ]),
    ("Inside a new tab", [
        ("tab_dispatch_ms", "Request to navigation", "Time from window.open to the start of navigation in the new tab, measured in the parent and child using their performance time origins."),
        ("tab_response_ms", "Navigation to first byte", "Time until the local page starts returning data. This includes browser request scheduling and server response. A difference here alone cannot identify its cause."),
        ("tab_render_ms", "First byte to visible content", "Time between the first response byte and first contentful paint. Each of these stages uses its own median, so adding these values may differ from the full tab timing."),
    ]),
    ("Memory use", [
        ("memory_1_mib", "One tab", "Combined physical memory footprint of the browser and its child processes with one test tab open."),
        ("memory_5_mib", "Five tabs", "Combined physical memory footprint of the browser and its child processes with five test tabs open."),
    ]),
]


def esc(value):
    return html.escape(str(value), quote=True)


def icon(browser):
    """Reuse the installed app marks where available. The HTML needs no files."""
    try:
        if browser == 'Atlas':
            data = (Path(__file__).resolve().parents[2] / 'Assets/Brand/Meridian.iconset/icon_128x128.png').read_bytes()
        else:
            raw = Path('/Applications/Google Chrome.app/Contents/Resources/app.icns').read_bytes()
            i = 8
            while i + 8 <= len(raw):
                key, length = struct.unpack('>4sI', raw[i:i+8])
                if length < 8 or i + length > len(raw):
                    return ''
                if key == b'ic07':
                    data = raw[i+8:i+length]
                    break
                i += length
            else:
                return ''
    except (OSError, IndexError):
        return ''
    if not data.startswith(b'\x89PNG') or len(data) > 100000:
        return ''
    return '<img alt="" width="48" height="48" src="data:image/png;base64,' + base64.b64encode(data).decode() + '">'


def parse_pairs(runs):
    pairs = {}
    for row in runs:
        key, name = row['pair'], row['browser']
        if name not in ('Atlas', 'Chrome'):
            raise ValueError('Expected Atlas or Chrome')
        pair = pairs.setdefault(key, {})
        if name in pair:
            raise ValueError(f'Duplicate launch for {name} in pair {key}')
        pair[name] = dict(row.get('metrics', {}))
        tabs = [e for e in row.get('events', []) if e['action'] == 'opened']
        if len(tabs) == 4:
            pair[name].update(
                tab_dispatch_ms=statistics.median(e['ms'] - e['fcp'] for e in tabs),
                tab_response_ms=statistics.median(e['ttfb'] for e in tabs),
                tab_render_ms=statistics.median(e['fcp'] - e['ttfb'] for e in tabs))
    return pairs


def valid(value):
    return type(value) in (int, float) and math.isfinite(value) and value >= 0


def number(n, precision=1):
    if n == 0:
        return '0'
    if 0 < n < 10**(-precision):
        return f'&lt;{10**(-precision):.{precision}f}'
    return f'{n:,.{precision}f}'.rstrip('0').rstrip('.') if precision else f'{n:,.0f}'


class Metric:
    def __init__(self, key, title, hint, pairs):
        self.key, self.title, self.hint = key, title, hint
        self.samples = []
        for pair_id, pair in pairs.items():
            a, c = [pair.get(browser, {}).get(key) for browser in ('Atlas', 'Chrome')]
            if valid(a) and valid(c):
                self.samples.append((pair_id, next(iter(pair)), a, c))
        self.n = len(self.samples)
        if not self.n:
            return
        self.unit = 'MiB' if key.endswith('_mib') else '%' if key.endswith('_pct') else 'ms'
        self.values = [[p[i] for p in self.samples] for i in (2, 3)]
        self.a, self.c = [statistics.median(v) for v in self.values]
        self.maximum = max(self.a, self.c)
        self.absolute = abs(self.a - self.c)
        self.gap = self.absolute if self.unit == '%' else 100 * self.absolute / (self.maximum or 1)
        self.leader = 'Atlas' if self.a < self.c else 'Chrome'
        self.color = self.leader.lower()
        self.wins = [sum(x < y for x, y in zip(col, other)) for col, other in (self.values, self.values[::-1])]
        self.agree = self.wins[0 if self.a < self.c else 1]
        if not self.absolute:
            self.result = 'Equal'
        elif self.gap < (2 if self.unit == '%' else 5):
            self.result = 'Close'
        elif self.n < 3:
            self.result = 'Limited data'
        elif self.agree * 3 < self.n * 2:
            self.result = 'Mixed'
        else:
            self.result = self.leader

    def fmt(self, value, raw=False):
        precision = 3 if raw else (2 if self.unit == 'ms' and value < 100 else 1)
        txt = number(value, precision)
        return txt + (f'&nbsp;{self.unit}' if self.unit != '%' else '%')

    def delta(self):
        return number(self.gap) + (' pp' if self.unit == '%' else '%')

    def bar(self, name, amount):
        width = 100 * amount / (self.maximum or 1)
        return (f'<span class="bar {name.lower()}" aria-hidden="true">'
                f'<span style="width:{width:.3f}%"></span></span>')

    def row(self):
        css = self.color if self.result == self.leader else 'muted'
        note = f'{self.delta()} less' if self.result == self.leader else f'{self.delta()} gap'
        if self.result == 'Equal':
            note = 'Same median'
        medians = ''.join(f'<span class="value {b.lower()}"><span class="mini">{b}</span>{self.fmt(x)}</span>'
                          for b, x in [('Atlas', self.a), ('Chrome', self.c)])
        rows = ''.join(f'<tr><th scope="row">{esc(p)}</th><td>{esc(first)}</td><td>{self.fmt(a, True)}</td><td>{self.fmt(c, True)}</td></tr>'
                       for p, first, a, c in self.samples)
        ranges = ''.join(f'<td>{self.fmt(min(v))} – {self.fmt(max(v))}</td>' for v in self.values)
        wins = self.wins
        counts = f'Atlas {wins[0]} · Chrome {wins[1]} · Equal {self.n - sum(wins)}'
        return f'''<details>
        <summary class="grid">
          <span class="test">{esc(self.title)}</span>{medians}
          <span class="bars">{self.bar("Atlas", self.a)}{self.bar("Chrome", self.c)}</span>
          <span class="result {css}"><strong>{self.result}</strong><small>{note}</small></span>
          <span class="caret" aria-hidden="true"></span>
        </summary>
        <div class="evidence">
          <div><p>{esc(self.hint)}</p><h4>Lower value by pair</h4><p>{counts}</p></div>
          <div class="scroll"><table aria-label="{esc(self.title)} by launch pair">
            <thead><tr><th>Pair</th><th>Launched first</th><th>Atlas</th><th>Chrome</th></tr></thead>
            <tbody>{rows}</tbody><tfoot><tr><th colspan="2">Range</th>{ranges}</tr></tfoot>
          </table></div>
        </div>
        </details>'''


def takeaway(items):
    # Use preselected, everyday measures to avoid picking the biggest percentage
    # from small timings. Unstable or small differences get neutral descriptions.
    results = []
    for options, label in [(('startup_ms', 'fresh_load_ms', 'fresh_fcp_ms'), 'startup'),
                           (('cached_load_ms', 'js_ms', 'dom_ms'), 'repeat'),
                           (('tab_open_ms',), 'tabs'),
                           (('memory_5_mib', 'memory_1_mib'), 'memory')]:
        metric = next((items[k] for k in options if k in items), None)
        if not metric:
            continue
        task = {'startup_ms': 'Startup', 'fresh_load_ms': 'First page load',
                'fresh_fcp_ms': 'First visible content', 'cached_load_ms': 'Repeat page load',
                'js_ms': 'JavaScript', 'dom_ms': 'Page updates', 'tab_open_ms': 'Link in a new tab',
                'memory_1_mib': 'Memory with one tab', 'memory_5_mib': 'Memory with five tabs'}[metric.key]
        if metric.result == metric.leader:
            lower = 'less memory' if label == 'memory' else 'less time'
            detail = (f'<b class="{metric.color}">{metric.leader}</b> '
                      f'{"used" if label == "memory" else "took"} {metric.delta()} {lower}')
        else:
            detail = {'Mixed': 'No consistent lead', 'Close': f'The medians differed by {metric.delta()}',
                      'Equal': 'The medians were equal', 'Limited data': 'Fewer than three complete pairs'}[metric.result]
        results.append(f'<div><h3>{task}</h3><div>{detail}</div></div>')
    return '<div class="summary">' + ''.join(results) + '</div>' if results else ''


def render(data, supplement=None):
    meta = data['meta']
    pairs = parse_pairs(data['runs'])
    items, sections = {}, []
    for title, specs in GROUPS:
        group = []
        for spec in specs:
            metric = Metric(*spec, pairs)
            if metric.n:
                group.append(metric.row())
                items[metric.key] = metric
        if group:
            sections.append(f'<section><h2>{title}</h2>{"".join(group)}</section>')
    if not items:
        raise ValueError('No complete pair of measurements available for comparison.')
    counts = [m.n for m in items.values()]
    n = str(max(counts)) if min(counts) == max(counts) else f'{min(counts)}–{max(counts)}'
    n += ' pair' if max(counts) == 1 else ' pairs'
    hardware = ' &nbsp;·&nbsp; '.join(esc(meta[k]) for k in ('machine', 'os') if meta.get(k))
    versions = 'Atlas ' + esc(meta.get('atlas', ''))
    if meta.get('cef'):
        versions += ' (Chromium ' + esc(meta['cef']) + ')'
    versions += ' &nbsp;·&nbsp; Chrome ' + esc(meta.get('chrome', ''))
    icons = [icon(b) for b in ('Atlas', 'Chrome')]
    if not all(icons):
        icons = ['', '']
    notes = meta.get('notes') or []
    if isinstance(notes, str):
        notes = [notes]
    notes = list(notes)
    sizes = {(r['env']['width'], r['env']['height']) for r in data['runs'] if 'width' in r.get('env', {})}
    if len(sizes) == 1:
        w, h = sizes.pop()
        notes.insert(1, f'Both browsers ran the web app tests in a {w} × {h} CSS pixel viewport.')
    if 'startup_ms' in items:
        starts = items['startup_ms'].samples
        first_wins = sum((a < c if first == 'Atlas' else c < a) for _, first, a, c in starts)
        notes.append(f"The browser launched first in each pair started faster in {first_wins} of {len(starts)} pairs. "
                     "Use the launch order column in the startup row to check how much order may have influenced the comparison.")
    focus = []
    for browser in ('Atlas', 'Chrome'):
        opened = [e['env'] for run in data['runs'] if run['browser'] == browser
                  for e in run.get('events', []) if e['action'] == 'opened' and 'focus' in e.get('env', {})]
        if opened and all(e['visible'] for e in opened):
            focus.append(f"{sum(e['focus'] for e in opened)} of {len(opened)} in {browser}")
    if len(focus) == 2:
        notes.append("All linked tabs reported being visible. Keyboard focus varied. The page reported focus on "
                     + " and ".join(focus) + " when sampled after load. The tab timings include how each browser handles these requests.")
    excluded = data.get('excluded', [])
    if excluded:
        changes = sum(e['reason'] == 'Background workload changed' for e in excluded)
        timeouts = sum(e['reason'].startswith('Timed out') for e in excluded)
        reasons = [f"{changes} due to changes in graphics activity"] if changes else []
        if timeouts:
            reasons.append(f"{timeouts} due to timeouts")
        if len(excluded) > changes + timeouts:
            reasons.append(f"{len(excluded) - changes - timeouts} due to incomplete measurements")
        notes.append("The benchmark discarded incomplete attempts (" + ", ".join(reasons)
                     + "). Each retry started the pair over.")
    notes = ''.join(f'<li>{esc(note)}</li>' for note in notes if note)
    scroll = (' The slow interval metric uses percentage points (pp), with gaps under two points marked close.'
              if 'scroll_slow_pct' in items else '')
    batches = (' Each processing, layout and canvas result within a launch is the median of five timed batches after two warm-ups.'
               if any(k in items for k in ('js_ms', 'json_ms', 'dom_ms', 'canvas_ms')) else '')
    switch = extra = ""
    if supplement:
        keys = ('machine', 'os', 'atlas', 'chrome', 'cef')
        if any(meta.get(k) != supplement['meta'].get(k) for k in keys):
            raise ValueError('Compare the same browsers and machine')
        extra = render(supplement).split('<!--start results-->')[1].split('<!--end results-->')[0]
        switch = """<nav aria-label="Test conditions"><button type="button" aria-pressed="true" aria-controls="normal">Standard</button><button type="button" aria-pressed="false" aria-controls="loaded">With graphics workload</button></nav>"""
    page = f'''<!doctype html>
<html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<meta name="color-scheme" content="light dark">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src data:; script-src 'unsafe-inline'">
<title>Atlas vs Chrome · Browser benchmark</title>
<style>{STYLE}</style></head>
<body><main>
<header>
  <div class="line"><span>Browser benchmark{" · With graphics workload" if meta.get('condition') == 'loaded' else ""}</span><span>{esc(meta.get("date", ""))}</span></div>
  <h1><span>{icons[0]}Atlas</span> <span class="vs">vs</span> <span>{icons[1]}Chrome</span></h1>
  <p class="spec">{hardware}</p>
  <p class="versions">{versions}</p>
  <p class="versions">Local test pages · Fresh profiles · Isolated Atlas test build · Installed Chrome release</p>
  {switch}
</header>
<div id="normal" class="panel"><!--start results-->
{takeaway(items)}
<div class="tools"><div><b>Median results</b> <span>· {n} per test</span></div>
  <button type="button" class="toggle" hidden>Show all runs</button>
</div>
<p class="guide">Lower is better. Bars share a scale within each row. Select a test to see its runs.</p>
<div class="grid legend" aria-hidden="true"><span>Test</span><span class="atlas">Atlas</span><span class="chrome">Chrome</span><span></span><span>Comparison</span></div>
{"".join(sections)}
<section class="methods">
<h2>How to read the results</h2>
<p>Each pair includes a fresh launch of both browsers, with the launch order alternating between pairs. Only complete pairs count for each test. The main rows show the median for each browser.{batches}</p>
<p>Differences use the larger median as the baseline. A drop from 100 ms to 80 ms means 20% less time. Gaps under 5% are marked close.{scroll} Values are rounded for display.</p>
<p>A browser leads a row if its median clears that threshold and it has a lower value in at least two thirds of the pairs, with at least three pairs measured. Larger gaps with weaker agreement are marked mixed. These are descriptive rules. Timings depend on the workload, browser version, system load and display conditions.</p>
{("<h3>Test conditions</h3><ul>" + notes + "</ul>") if notes else ""}
</section>
<!--end results--></div>
<div id="loaded" class="panel" hidden>{extra}</div>
</main><script>
for (const panel of document.querySelectorAll('.panel')) {{
    const toggle = panel.querySelector('.toggle');
    if (!toggle) continue;
    const rows = Array.from(panel.querySelectorAll('details'));
    const allOpen = () => rows.every(row => row.open);
    const update = () => {{ toggle.textContent = allOpen() ? 'Hide all runs' : 'Show all runs'; }};
    rows.forEach(row => row.addEventListener('toggle', update));
    toggle.addEventListener('click', () => {{
        const target = !allOpen();
        rows.forEach(row => row.open = target);
        update();
    }});
    toggle.hidden = false;
}}
const buttons = document.querySelectorAll('nav button');
buttons.forEach(b=>b.addEventListener('click',()=>{{
    buttons.forEach(el=>{{
        el.setAttribute('aria-pressed',el===b?'true':'false');
        document.getElementById(el.getAttribute('aria-controls')).hidden=el!==b;
    }});
}}));
</script></body></html>'''

    # Keep the original data keys and previously published reports comparable.
    if meta.get("product") == "TACTIX Meridian":
        page = re.sub(r"\bAtlas\b", "TACTIX Meridian", page)
    return page

STYLE = """
:root {
  color-scheme: light dark;
  --paper:#fcfcfb; --ink:#181a1d; --muted:#626873; --line:#e1e4e5; --soft:#f1f3f4;
  --atlas:#007566; --chrome:#375fc1; --atlas-bar:#179886; --chrome-bar:#5279d4;
}
@media(prefers-color-scheme:dark) {
  :root { --paper:#151719; --ink:#f3f4f4; --muted:#b1b8c1; --line:#33383c; --soft:#212529;
    --atlas:#73dbca; --chrome:#9dbbff; --atlas-bar:#57c4b1; --chrome-bar:#88a7f0; }
}
* { box-sizing:border-box }
body { background:var(--paper); color:var(--ink); margin:0;
  font:15px/1.5 -apple-system,BlinkMacSystemFont,"Segoe UI",system-ui,sans-serif;
  font-variant-numeric:tabular-nums; -webkit-font-smoothing:antialiased }
main { width:min(1060px,92%); margin:auto; padding:38px 0 65px }
header { margin-bottom:24px }
nav {display:inline-flex;gap:4px;padding:4px;background:var(--soft);border-radius:12px;margin-top:20px}
nav button {font-size:13px;padding:7px 12px;border:none;border-radius:9px;color:var(--muted);background:transparent;cursor:pointer}
nav button[aria-pressed="true"] {background:var(--paper);color:var(--ink);box-shadow:0 1px 4px #0002;font-weight:600}
.panel .summary {margin:0 0 28px}
[hidden]{display:none!important}
.line,.tools { display:flex; align-items:center; justify-content:space-between; gap:10px }
.line { font-size:13px; color:var(--muted); padding-bottom:16px; border-bottom:1px solid var(--line) }
.line span:first-child { color:var(--ink); font-weight:600 }
h1,h2,h3,h4,p { margin:0 }
h1,h1 span { display:flex; align-items:center }
h1 { font-size:clamp(30px,5.1vw,55px); letter-spacing:-.052em; line-height:1.2; font-weight:660; margin:32px 0 12px; gap:.34em }
h1 span { gap:.15em }
h1 img { width:1.12em; height:1.12em }
h1 .vs { color:var(--muted); font-weight:430; font-size:.65em; letter-spacing:-.04em }
.spec { font-weight:500 }
.versions,.guide,.tools span { color:var(--muted); font-size:13px }
.versions { margin-top:3px; overflow-wrap:anywhere }
.summary { display:flex; padding:20px 0; margin:28px 0 0; border-block:1px solid var(--line) }
.summary>div { flex:1; padding:0 24px; border-left:1px solid var(--line); font-size:16px; line-height:1.35; font-weight:500; letter-spacing:-.01em }
.summary>div:first-child { padding-left:0; border-left:0 }
.summary>div:last-child { padding-right:0 }
.summary h3 { color:var(--muted); font-size:13px; font-weight:450; margin-bottom:5px; letter-spacing:0 }
.tools b { font-size:21px; font-weight:630; letter-spacing:-.03em }
.tools span { margin-left:4px }
button { border:1px solid var(--line); padding:7px 14px; border-radius:99px; font:inherit; background:var(--paper); font-weight:550; font-size:13px; color:inherit; cursor:pointer }
button:hover,summary:hover { background:var(--soft) }
:focus-visible { outline:2px solid var(--chrome); outline-offset:3px }
.guide { margin:6px 0 18px }
.grid { display:grid; grid-template-columns:minmax(205px,2.12fr) minmax(91px,.92fr) minmax(91px,.92fr) minmax(118px,2fr) minmax(85px,.94fr) 12px; align-items:center; gap:16px }
.legend { position:sticky; top:0; z-index:1; font-size:12px; color:var(--muted); font-weight:600; border-bottom:1px solid var(--line); padding:10px 0; background:var(--paper) }
.legend>span:nth-child(2),.legend>span:nth-child(3),.legend>span:nth-child(5) { text-align:right }
section>h2,.evidence h4 { font-size:12px; color:var(--muted); font-weight:620; letter-spacing:.07em; text-transform:uppercase }
section>h2 { margin:22px 0 5px }
details { border-bottom:1px solid var(--line); scroll-margin-top:55px }
summary { list-style:none; padding:12px 0; cursor:pointer; transition:background .12s }
summary::-webkit-details-marker { display:none }
.test,.value { font-size:14px; font-weight:540 }
.atlas { color:var(--atlas); --bar:var(--atlas-bar) }
.chrome { color:var(--chrome); --bar:var(--chrome-bar) }
.value,.result { text-align:right; white-space:nowrap }
.mini { display:none }
.bars { display:grid; gap:5px; margin:0 4px }
.bar,.bar span { display:block; height:7px; border-radius:3px; background:var(--soft) }
.bar span { background:var(--bar) }
.result { font-size:13px; line-height:1.35 }
.result strong { font-weight:620 }
.result small { display:block; color:var(--muted); font-size:12px }
.muted strong { color:var(--muted); font-weight:500 }
.caret { width:7px; height:7px; border:solid var(--muted); border-width:0 1.5px 1.5px 0; transform:rotate(45deg); transition:transform .15s }
details[open] .caret { transform:rotate(225deg) }
.evidence { display:grid; grid-template-columns:1fr 1.45fr; align-items:start; gap:30px; padding:20px; margin-bottom:16px; background:var(--soft); border-radius:12px; font-size:13px }
.evidence h4 { margin:20px 0 4px; font-size:11px }
.scroll { overflow:auto; max-width:100% }
table { border-collapse:collapse; width:100%; font-size:12px; white-space:nowrap }
th { font-weight:560 }
td,th { padding:4px 6px; text-align:right }
thead,tfoot { color:var(--muted) }
thead { border-bottom:1px solid var(--line) }
tfoot { border-top:1px solid var(--line) }
th:first-child,td:nth-child(2) { text-align:left }
tbody tr:hover { background:var(--paper) }
.methods { margin-top:44px; max-width:84ch; color:var(--muted); font-size:14px; line-height:1.6; overflow-wrap:anywhere }
.methods h2,.methods h3 { color:var(--ink); letter-spacing:-.01em; text-transform:none; font-size:19px; font-weight:600; margin:24px 0 6px }
.methods h3 { font-size:16px }
.methods p+p { margin-top:10px }
.methods ul { padding-left:18px; margin:0 }
.methods li+li { margin-top:5px }
@media(max-width:820px) {
  main { padding-top:20px }
  .grid { gap:9px; grid-template-columns:minmax(165px,2fr) 85px 85px 1.5fr 82px 10px }
  .summary>div { font-size:14px; padding:0 15px }
  .evidence { grid-template-columns:1fr; gap:12px }
  .evidence h4 { margin-top:10px }
}
@media(max-width:660px) {
  main { width:90% }
  .line { font-size:12px }
  h1 { margin-top:24px; font-size:clamp(24px,7.7vw,42px) }
  .spec { font-size:14px }
  .summary { display:grid; gap:12px; margin-top:18px; padding:16px 0 }
  .summary>div { border:0; padding:0; display:grid; grid-template-columns:1fr 1.28fr; gap:12px }
  .summary h3 { margin:0 }
  header { margin-bottom:24px }
  .tools span { margin:0; display:block }
  .tools b { font-size:18px }
  .guide { margin-top:9px }
  .grid { grid-template-columns:1fr 1.06fr 16px; gap:5px 8px }
  .legend { display:none }
  .test { grid-column:1 / span 2; margin-bottom:4px }
  .value { display:flex; justify-content:space-between; gap:3px; grid-column:1; font-size:12px }
  .mini { display:inline; font-weight:550 }
  .bars { grid-area:2/2/4/4; align-self:stretch; align-content:space-around; gap:0; margin:0 }
  .result { grid-area:4/1/5/4; text-align:left; display:flex; align-items:baseline; gap:7px; margin-top:4px }
  .caret { grid-area:1/3; justify-self:center }
  .evidence { padding:12px }
  td,th { padding:4px; font-size:11px }
}
@media print {
  :root { --paper:white; --ink:#111; --muted:#555; --line:#ddd; --soft:#f4f4f4; --atlas:#006754; --chrome:#2849a0; --atlas-bar:#199784; --chrome-bar:#4e72c1 }
  main { padding-top:0; width:100% }
  .legend { position:static }
  .bar { print-color-adjust:exact; -webkit-print-color-adjust:exact }
  .caret,button { display:none }
  details,.summary { break-inside:avoid }
  h2 { break-after:avoid }
}
"""


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("input", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--loaded",type=Path)
    parser.add_argument("--csv",type=Path)
    args = parser.parse_args()
    extra=json.loads(args.loaded.read_text(encoding='utf-8')) if args.loaded else None
    data=json.loads(args.input.read_text(encoding='utf-8'))
    page = render(data, extra)
    args.output.write_text(page, encoding='utf-8')
    if args.csv:
        keys = [spec[0] for _, specs in GROUPS for spec in specs]
        with args.csv.open('w', encoding='utf-8', newline='') as out:
            writer=csv.writer(out)
            writer.writerow(['condition','pair','order','browser',*keys])
            for batch in [data, extra]:
                if not batch:
                    continue
                for pair_id, pair in parse_pairs(batch['runs']).items():
                    for order,(browser,metrics) in enumerate(pair.items(),1):
                        name = batch['meta'].get('product', browser) if browser == 'Atlas' else browser
                        writer.writerow([batch['meta']['condition'],pair_id,order,name,
                            *[round(metrics[key],4) if valid(metrics.get(key)) else '' for key in keys]])


if __name__ == "__main__":
    main()
