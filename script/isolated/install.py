#!/usr/bin/env python3
"""Replace a fully verified TACTIX Meridian.app via one filesystem swap after a clean quit."""
import argparse
import ctypes
import datetime
import filecmp
import os
from pathlib import Path
import shutil
import signal
import subprocess as sp
import tempfile
import time

import build
from daily import APP, CANDIDATE, installed_app, metadata, verify_candidate

SUPPORT = Path.home() / 'Library/Application Support'
BINARY = 'Contents/MacOS/Atlas'
HOST = 'Contents/XPCServices/AtlasHost.xpc/Contents/MacOS/AtlasHost'


def running(app=None):
    if app is None:
        app = installed_app(APP)
    processes = {}
    for row in build.output('ps', '-axo', 'pid=,ppid=,comm=').splitlines():
        fields = row.strip().split(None, 2)
        if len(fields) == 3 and fields[2].startswith(str(app) + '/Contents/'):
            processes[int(fields[0])] = (int(fields[1]), fields[2])
    return processes


def close_browser():
    current = installed_app(APP)
    processes = running()
    owners = [pid for pid, (_, path) in processes.items() if path == str(current / BINARY)]
    if len(owners) > 1:
        raise SystemExit('Several copies of the browser are running. The app was preserved.')
    if owners:
        # The app handles TERM by scheduling NSApp.terminate and waiting for
        # encrypted session persistence, account rotation and CEF cookie flush.
        print('Waiting for TACTIX Meridian to save its sessions and close cleanly.', flush=True)
        pid = owners[0]
        if running().get(pid, (0, None))[1] == str(current / BINARY):
            try:
                os.kill(pid, signal.SIGTERM)
            except ProcessLookupError:
                pass
    deadline = time.monotonic() + 60
    while running() and time.monotonic() < deadline:
        time.sleep(0.2)
    if running() or sp.run(['lsof', '-t', '--', current / BINARY], capture_output=True).stdout:
        raise SystemExit('The browser is still running. No app or profile files were replaced.')


def verify_copy(source, destination):
    # Do not follow Chromium links or log filenames from profile storage.
    if source.is_symlink():
        return destination.is_symlink() and os.readlink(source) == os.readlink(destination)
    if destination.is_symlink():
        return False
    if source.is_file():
        return destination.is_file() and filecmp.cmp(source, destination, shallow=False)
    if not source.is_dir() or not destination.is_dir():
        return False
    children = set(os.listdir(source))
    return children == set(os.listdir(destination)) and all(
        verify_copy(source / child, destination / child) for child in children)


def backup_profiles(support, destination):
    # Back up on the first XPC install and bundle rename. Retain ciphertext as
    # ciphertext. No exports, key access, browser DB parsing or record rewrites.
    library = support.parent
    preferences = library / 'Preferences'
    sources = [support / 'NativeAtlas', support / 'NativeChrome',
               preferences / (build.DAILY_ID + '.plist'),
               *preferences.glob('com.ziz.atlas.profile.*.plist')]
    for source in sources:
        if not source.exists():
            continue
        if source.is_symlink():
            raise SystemExit('Unexpected storage link. The upgrade stopped before replacement.')
        copy = destination / source.name
        if copy.exists() or copy.is_symlink():
            raise SystemExit('Backup destination is occupied. No existing copy was changed.')
        sp.run(['cp', '-cRpP', source, copy], check=True, capture_output=True)
        if not verify_copy(source, copy):
            raise SystemExit('Could not verify a full, consistent profile backup. The browser was preserved.')
    print('Verified the closed-browser backup, including encrypted sessions and website data.', flush=True)


def swap(first, second):
    # Darwin renamex_np(RENAME_SWAP). Both bundles live on the same filesystem.
    rename = ctypes.CDLL(None, use_errno=True).renamex_np
    rename.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint]
    rename.restype = ctypes.c_int
    if rename(os.fsencode(first), os.fsencode(second), 0x00000002):
        raise OSError(ctypes.get_errno(), 'Could not exchange app bundles atomically')


def install():
    verify_candidate(CANDIDATE)
    if running(CANDIDATE):
        raise SystemExit('The candidate is running. The browser was preserved.')
    APP.parent.mkdir(exist_ok=True)
    current = installed_app(APP)
    if not current.exists():
        CANDIDATE.rename(APP)
        return
    first = current != APP or metadata(current).get('AtlasBrowserProcess') != 'XPC'
    if first:
        parent = SUPPORT / 'Atlas Upgrades'
        parent.mkdir(mode=0o700, exist_ok=True)
        prefix = datetime.datetime.now().strftime('%Y%m%d-%H%M%S-')
        recovery = Path(tempfile.mkdtemp(dir=parent, prefix=prefix))
    else:
        recovery = build.CACHE / 'rollback'
        recovery.mkdir(mode=0o700, exist_ok=True)
    if current.stat().st_dev != CANDIDATE.stat().st_dev or current.stat().st_dev != recovery.stat().st_dev:
        raise SystemExit('The app and its rollback directory must be on the same volume.')
    previous = recovery / 'Atlas.previous'
    if previous.exists() and (previous.is_symlink() or metadata(previous)['CFBundleIdentifier'] != build.DAILY_ID):
        raise SystemExit('Unexpected rollback directory contents. The existing files were preserved.')
    close_browser()
    if first:
        backup_profiles(SUPPORT, recovery)
    if running() or running(CANDIDATE):
        raise SystemExit('A browser reopened during preparation. No files were replaced.')
    if installed_app(APP) != current:
        raise SystemExit('The installation changed during preparation. Both apps were preserved.')
    swap(CANDIDATE, current)
    target = current
    try:
        if current != APP:
            # Rename the signed bundle once. Retain the original bundle ID,
            # website store and vault, along with a verified rollback copy.
            rename = ctypes.CDLL(None, use_errno=True).renamex_np
            rename.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint]
            if rename(os.fsencode(current), os.fsencode(APP), 0x00000004):  # RENAME_EXCL
                raise OSError(ctypes.get_errno(), 'Cannot move the updated browser')
            target = APP
        build.verify(APP)
        if previous.exists():
            shutil.rmtree(previous)
        CANDIDATE.rename(previous)
    except BaseException:
        if not running(target):
            swap(CANDIDATE, target)
            if target != current:
                target.rename(current)
        raise
    print(f'Previous bundle preserved in {recovery}', flush=True)


def check_live():
    deadline = time.monotonic() + 45
    while time.monotonic() < deadline:
        processes = running()
        ui = [pid for pid, (_, path) in processes.items() if path == str(APP / BINARY)]
        host = [pid for pid, (_, path) in processes.items() if path == str(APP / HOST)]
        helpers = [parent for parent, path in processes.values() if '/Meridian Helper' in path]
        if len(ui) == len(host) == 1 and helpers and all(parent == host[0] for parent in helpers):
            def has_engine(pid):
                result = sp.run(['lsof', '-nP', '-p', str(pid), '-Fn'], capture_output=True, check=True)
                return b'/Chromium Embedded Framework.framework/' in result.stdout
            if has_engine(host[0]) and not has_engine(ui[0]):
                print(f'Verified TACTIX Meridian UI {ui[0]}, Chromium host {host[0]}, {len(helpers)} service helpers.')
                return
        time.sleep(0.3)
    raise SystemExit('TACTIX Meridian was installed. The browser service has not finished starting. Check for a Keychain prompt.')


if __name__ == '__main__':
    os.umask(0o077)
    parser = argparse.ArgumentParser(description=__doc__)
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument('--build-only', action='store_true')
    modes.add_argument('--verify', action='store_true')
    modes.add_argument('--check-live', action='store_true')
    args = parser.parse_args()
    if not args.check_live:
        install()
        print(f'Installed TACTIX Meridian {metadata(APP)["CFBundleShortVersionString"]} at {APP}', flush=True)
        if not args.build_only:
            flags = ['--args', '--verify-restoration'] if args.verify else []
            build.run('open', APP, *flags)
    if args.verify or args.check_live:
        check_live()
