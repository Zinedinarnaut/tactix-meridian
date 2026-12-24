#!/usr/bin/env python3
"""Check browser GPU output in a disposable loopback-only benchmark profile."""
import json
from pathlib import Path
import bench

def check(browser, pair, epoch, events):
    if len(events) != 1 or events[0]['action'] != 'done':
        raise RuntimeError('Incomplete WebGL/WebGPU run')
    result = events[0]
    if not result['webglPixel'] or not result['webgpuCompute']:
        raise RuntimeError('Graphics output incorrect: ' + str(result))
    if 'Metal' not in result['renderer'] or result['fallback']:
        raise RuntimeError('Expected an Apple Metal renderer: ' + str(result))
    return result

if __name__ == '__main__':
    bench.version('Atlas')
    data = Path(__file__).with_name('metal.html').read_bytes()
    pages = {'/start': ('text/html; charset=utf-8', data)}
    result = bench.trial('Atlas', 1, pages, bench.WORK/'launch', False, bench.competing(), collector=check)
    print(json.dumps(result, indent=2))
