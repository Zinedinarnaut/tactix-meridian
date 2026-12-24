#!/usr/bin/env python3
"""Build and validate the normal TACTIX Meridian.app before touching any running browser."""
import argparse
import hashlib
import os
from pathlib import Path
import plistlib
import shutil
import subprocess as sp
import sys
import tempfile

import build

APP = build.ROOT / 'dist/TACTIX Meridian.app'
CANDIDATE = build.CACHE / 'ready' / APP.name


def installed_app(destination):
    # Resolve the original bundle before signing or initiating a clean quit.
    legacy = destination.with_name('Atlas.app')
    if legacy == destination:
        return destination
    if legacy.is_symlink() or destination.is_symlink() or (legacy.exists() and destination.exists()):
        raise SystemExit('Ambiguous installation. Both app locations were preserved.')
    return legacy if legacy.exists() else destination


def metadata(app):
    return plistlib.loads((app / 'Contents/Info.plist').read_bytes())


def certificate(bundle):
    # Inspect only the public signing certificate. No private key is exported.
    with tempfile.TemporaryDirectory(dir=build.CACHE) as directory:
        sp.run(['codesign', '-d', '--extract-certificates', bundle.resolve()], cwd=directory,
               check=True, capture_output=True)
        leaf = Path(directory) / 'codesign0'
        return hashlib.sha1(leaf.read_bytes()).hexdigest().upper() if leaf.exists() else None


def signing_identity():
    requested = os.environ.get('CTOS_SIGNING_IDENTITY') or os.environ.get('ATLAS_SIGNING_IDENTITY')
    if requested:
        return requested
    current_app = installed_app(APP)
    if not current_app.exists():
        return '-'
    current = certificate(current_app)
    if not current:
        return '-'
    if current not in build.output('security', 'find-identity', '-p', 'codesigning', '-v'):
        raise SystemExit('The signing identity of the installed browser is unavailable. The app was preserved.')
    return current


def verify_candidate(app):
    if app.is_symlink() or metadata(app)['CFBundleIdentifier'] != build.DAILY_ID:
        raise SystemExit('Unexpected app in the Meridian staging directory.')
    build.verify(app)
    info = metadata(app)
    renderer = app / "Contents/Frameworks/libAtlasTextual.dylib"
    resources = app / "Contents/Resources"
    if (renderer.is_symlink() or not renderer.is_file() or certificate(renderer) != certificate(app)
            or any(not (resources / name).is_dir() for name in
                   ("textual_Textual.bundle", "swiftui-math_SwiftUIMath.bundle"))
            or not (resources / "Dot/recall.py").is_file()):
        raise SystemExit("Missing or incorrectly signed Dot components in the staged app.")
    for name in ("atlas-men", "atlas-zero"):
        helper = app / "Contents/Helpers" / name
        if helper.is_symlink() or not helper.is_file() or certificate(helper) != certificate(app):
            raise SystemExit(f"Missing or mismatched signed {name} helper in TACTIX Meridian.")
    if any(info[key] != value for key, value in build.version().items()):
        raise SystemExit('Staged version differs from the current source. Rebuild before installing.')
    if certificate(app) != certificate(app / 'Contents/XPCServices/AtlasHost.xpc'):
        raise SystemExit('The Chromium service must use the same identity as TACTIX Meridian.')
    current_app = installed_app(APP)
    if current_app.exists():
        if current_app.is_symlink() or metadata(current_app)['CFBundleIdentifier'] != build.DAILY_ID:
            raise SystemExit('Unexpected bundle in the daily browser location.')
        build.run('codesign', '--verify', '--strict', '--deep', current_app)
        if (current_app / 'Contents/embedded.provisionprofile').exists() and not (app / 'Contents/embedded.provisionprofile').exists():
            raise SystemExit('Provide the existing managed passkey signing profile before replacing this build.')
        old = certificate(current_app)
        if old and old != certificate(app):
            raise SystemExit('The staged signing identity does not match the installed browser. Refusing a silent identity change.')
        if int(metadata(current_app)['CFBundleVersion']) > int(info['CFBundleVersion']):
            raise SystemExit('The installed browser is newer than this build.')
        if metadata(current_app).get('SUPublicEDKey') and metadata(current_app)['SUPublicEDKey'] != info['SUPublicEDKey']:
            raise SystemExit('A local browser rebuild cannot change the trusted update key.')


def stage(debug=False):
    build.prepare(False)
    identity = signing_identity()
    profile_args = None
    if 'ATLAS_MAC_WEBAUTHN_PROFILE' in os.environ:
        profile_args = ['--profile', os.environ['ATLAS_MAC_WEBAUTHN_PROFILE'],
                        '--team', os.environ.get('ATLAS_MAC_WEBAUTHN_TEAM_ID', ''), '--identity=' + identity]
        build.run(sys.executable, build.ROOT / 'script/mac_website_passkey_signing.py', *profile_args)
    config = 'debug' if debug else 'release'
    helpers = ('atlas-men', 'atlas-zero')
    cargo = shutil.which('cargo') or Path.home() / '.cargo/bin/cargo'
    sdk = build.output('xcrun', '--sdk', 'macosx', '--show-sdk-path').strip()
    for name in helpers:
        crate = build.ROOT / 'Rust' / name
        # Include the SDK path in Cargo's link inputs so a cached helper from
        # a previous Xcode installation cannot silently enter the new bundle.
        sp.run([cargo, 'rustc', '--locked', '--offline', '--release', '--target-dir', crate / 'target',
                '--bin', name, '--', '-C', 'link-arg=-isysroot', '-C', f'link-arg={sdk}'],
               cwd=crate, env=dict(os.environ, SDKROOT=sdk, MACOSX_DEPLOYMENT_TARGET='14.0'), check=True)
    build.run(build.ROOT / 'script/atlas_swift.sh', 'build', '-c', config, '--product', 'Atlas', '-j', '4')
    binary = Path(build.output('swift', 'build', '-c', config, '--show-bin-path').strip()) / 'Atlas'
    with tempfile.TemporaryDirectory(dir=build.CACHE) as directory:
        work = Path(directory)
        shutil.copy2(binary, work / 'Atlas')
        for name in helpers:
            shutil.copy2(build.ROOT / 'Rust' / name / 'target/release' / name, work / name)
            build.verify_macos_link(work / name, '14.0')
        build.compile_host(work, 'daily')
        app = work / APP.name
        print('Signing TACTIX Meridian with its bundled Chromium service', flush=True)
        build.stage(work, app, 'daily', identity, profile_args)
        verify_candidate(app)
        CANDIDATE.parent.mkdir(mode=0o700, exist_ok=True)
        if CANDIDATE.exists():
            if (CANDIDATE.is_symlink() or metadata(CANDIDATE).get('CFBundleIdentifier') != build.DAILY_ID
                    or metadata(CANDIDATE).get('AtlasBrowserProcess') != 'XPC'):
                raise SystemExit('Unexpected item in the staging directory. It was preserved.')
            if sp.run(['lsof', '-t', '--', CANDIDATE / 'Contents/MacOS/Atlas'], capture_output=True).stdout:
                raise SystemExit('The staged app is running. Close it before restaging.')
            CANDIDATE.rename(work / 'previous-stage')
        app.rename(CANDIDATE)
    print('Verified the staged TACTIX Meridian.app. The current installation has not been changed.', flush=True)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--debug', action='store_true')
    options = parser.parse_args()
    stage(options.debug)
