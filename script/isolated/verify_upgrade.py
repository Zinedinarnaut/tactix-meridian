#!/usr/bin/env python3
"""Exercise the actual old and new CEF bridges on one generated profile tree."""
import http.server
import os
from pathlib import Path
import plistlib
import shutil
import subprocess as sp
import tempfile
import threading
import uuid
import build
import fixture


def check(work, server):
    legacy = work / 'Previous.app'
    current = work / 'Current.app'
    binary = legacy / 'Contents/MacOS/Seed'
    binary.parent.mkdir(parents=True)
    flags = [*build.FLAGS, '-DATLAS_ISOLATION_TEST=1', '-I', build.ROOT / '.cef/current']
    build.run('xcrun', 'clang++', *flags, '-DLEGACY=1', build.HERE / 'Upgrade.mm',
              build.BRIDGE / 'ChromiumBridge.mm', build.ROOT / '.cef/build/libcef_dll_wrapper/libcef_dll_wrapper.a',
              *build.LINK, '-o', binary)
    build.compile_host(work, 'test')
    build.run('xcrun', 'clang++', *flags, build.HERE / 'Upgrade.mm',
              *(build.SOURCES / (name + '.mm') for name in ('Client', 'Session', 'Presentation', 'Prompts')),
              *build.LINK, '-o', work / 'Probe')
    info = build.stage(work, current, 'probe')
    info.update(CFBundleIdentifier='test.local.atlas.legacy.' + str(uuid.uuid4()), CFBundleExecutable='Seed')
    (legacy / 'Contents/Info.plist').write_bytes(plistlib.dumps(info))
    build.run(build.ROOT / 'script/stage_chromium.sh', legacy)
    build.sign(legacy, '-', nested=True)
    root = Path(tempfile.gettempdir()) / ('atlas-test-' + info['AtlasTestRun'])
    root.mkdir(mode=0o700)
    try:
        for name, exe in [('Previous in-process browser', binary), ('New XPC service', current / 'Contents/MacOS/Probe')]:
            env = dict(os.environ)
            if exe == binary:
                env.update(NATIVE_CHROME_USER_DATA_DIR=str(root), NATIVE_CHROME_TESTING='1')
            result = sp.run([exe, str(server.server_port)], env=env, capture_output=True, timeout=90)
            if result.returncode or result.stderr.count(b'PASS generated profile') != 3:
                for line in result.stderr.splitlines():
                    if line.startswith(b'Synthetic async '):
                        print(line.decode(errors='replace')[:140])
                raise RuntimeError(f'{name} failed at stage {result.returncode}, completed profiles '
                                   f'{result.stderr.count(b"PASS generated profile")}')
            print(f'PASS {name} checked Personal, a named profile and a private context', flush=True)
        print('PASS cookies and local storage survived the bridge upgrade, with private data excluded')
    finally:
        shutil.rmtree(root)


if __name__ == '__main__':
    build.prepare(False)
    with tempfile.TemporaryDirectory(dir=build.CACHE) as directory, \
         http.server.ThreadingHTTPServer(('127.0.0.1', 0), fixture.Fixture) as server:
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            check(Path(directory), server)
        finally:
            server.shutdown()
            thread.join()
