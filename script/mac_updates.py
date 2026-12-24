#!/usr/bin/env python3
"""Prepare signed Mac releases. Private update keys remain in macOS Keychain."""
import argparse
import base64
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import tempfile
from urllib.parse import urlsplit
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parent.parent
SDK = ROOT / ".build/artifacts/sparkle/Sparkle"
PUBLIC_KEY = ROOT / "Resources/Updates/mac-ed25519.pub"
KEYCHAIN_ACCOUNT = "com.ziz.native-atlas.updates.ed25519"
FEED_PATH = "/v1/browser/updates/macos/appcast.xml"
RELEASE_PATH = "/v1/browser/updates/macos/"
SPARKLE_XML = "http://www.andymatuschak.org/xml-namespaces/sparkle"


class ReleaseError(Exception):
    pass


def secure_url(address):
    try:
        url = urlsplit(address)
        valid = (url.scheme == "https" and bool(url.hostname) and not url.username
                 and not url.password and not url.query and not url.fragment
                 and url.port in (None, 443) and not any(c.isspace() for c in address))
    except ValueError:
        valid = False
    if not valid:
        raise ReleaseError("Update addresses must use HTTPS without credentials, query strings or fragments.")
    return url


def public_key(text):
    if not isinstance(text, str):
        raise ReleaseError("Invalid public update key.")
    try:
        value = base64.b64decode(text.strip(), validate=True)
    except (ValueError, TypeError) as error:
        raise ReleaseError("Invalid public update key.") from error
    if len(value) != 32 or not any(value):
        raise ReleaseError("Invalid public update key.")
    return value


def tool(name):
    path = SDK / "bin" / name
    if not path.is_file():
        raise ReleaseError("Run swift package --disable-keychain resolve before preparing Mac updates.")
    return str(path)


def run(args):
    # Capture tool diagnostics: never relay raw Keychain output or signing state.
    result = subprocess.run([str(arg) for arg in args], capture_output=True, text=True)
    if result.returncode:
        raise ReleaseError(f"{Path(args[0]).name} failed. Check signing/key access and retry; the previous release was preserved.")
    return result.stdout


def keychain_public_key(create=False):
    args = [tool("generate_keys"), "--account", KEYCHAIN_ACCOUNT]
    if not create:
        args.append("-p")
    output = run(args)
    # generate_keys' normal and -p modes only print the public key. Never use -x.
    for candidate in re.findall(r"[A-Za-z0-9+/]{43}=", output):
        try:
            public_key(candidate)
            return candidate
        except ReleaseError:
            pass
    raise ReleaseError("The public update key could not be read from Meridian’s Keychain item.")


def init_key():
    value = keychain_public_key(create=True)
    if PUBLIC_KEY.exists() and public_key(PUBLIC_KEY.read_text()) != public_key(value):
        raise ReleaseError("The trusted public key differs from this Keychain key. Refusing an implicit key rotation.")
    PUBLIC_KEY.parent.mkdir(parents=True, exist_ok=True)
    PUBLIC_KEY.write_text(value + "\n")
    print(json.dumps({"public_key_path": str(PUBLIC_KEY), "keychain_account": KEYCHAIN_ACCOUNT}))


def configure(info_path):
    with info_path.open("rb") as file:
        info = plistlib.load(file)
    if not PUBLIC_KEY.is_file():
        raise ReleaseError("Initialize the update key with script/mac_updates.py init-key first.")
    text = PUBLIC_KEY.read_text().strip()
    public_key(text)
    address = os.environ.get("ATLAS_UPDATE_FEED_URL")
    if not address:
        origin = info.get("CTOSAccountServiceURL", "")
        parts = secure_url(origin)
        if parts.path not in ("", "/"):
            raise ReleaseError("The account origin must not contain a path.")
        address = origin.rstrip("/") + FEED_PATH
    secure_url(address)
    if urlsplit(address).path != FEED_PATH:
        raise ReleaseError("The configured update address has an unexpected path.")
    info.update({
        "SUFeedURL": address, "SUPublicEDKey": text,
        "SURequireSignedFeed": True, "SUVerifyUpdateBeforeExtraction": True,
        "SUSignedFeedFailureExpirationInterval": 0,
        "SUEnableAutomaticChecks": True, "SUAutomaticallyUpdate": False,
        "SUScheduledCheckInterval": 86400,
        "SUEnableSystemProfiling": False, "SUEnableJavaScript": False,
    })
    with info_path.open("wb") as file:
        plistlib.dump(info, file)


def stage_framework(app):
    source = SDK / "Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework"
    if not source.is_dir():
        raise ReleaseError("The pinned Sparkle framework is unavailable. Resolve SwiftPM dependencies first.")
    destination = app / "Contents/Frameworks/Sparkle.framework"
    # Reusing an old destination may leave stale helpers. ditto preserves symlinks.
    if destination.exists():
        shutil.rmtree(destination)
    run(["/usr/bin/ditto", source, destination])
    licenses = app / "Contents/Resources/Licenses"
    licenses.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(SDK / "LICENSE", licenses / "Sparkle-LICENSE.txt")


def validate_bundle(info, origin):
    if info.get("CFBundleIdentifier") != "com.ziz.native-atlas":
        raise ReleaseError("Refusing to publish an unrelated application.")
    build = info.get("CFBundleVersion", "")
    version = info.get("CFBundleShortVersionString", "")
    if not isinstance(build, str) or not re.fullmatch(r"[1-9][0-9]*(?:\.[0-9]+){0,2}", build):
        raise ReleaseError("A positive numeric CFBundleVersion is required.")
    if not isinstance(version, str) or not re.fullmatch(r"[0-9]+(?:\.[0-9]+){1,3}", version):
        raise ReleaseError("A numeric release version is required.")
    expected_feed = origin.rstrip("/") + FEED_PATH
    if (info.get("SUFeedURL") != expected_feed or info.get("SURequireSignedFeed") is not True
            or info.get("SUVerifyUpdateBeforeExtraction") is not True
            or info.get("SUSignedFeedFailureExpirationInterval") != 0):
        raise ReleaseError("The application does not require signed updates from this release origin.")
    if public_key(info.get("SUPublicEDKey", "")) != public_key(PUBLIC_KEY.read_text()):
        raise ReleaseError("The application's public update key differs from the trusted release key.")
    return build, version


def validate_appcast(path, archive, origin, build):
    # Verification happens through the official Sparkle tool before publication.
    run([tool("sign_update"), "--account", KEYCHAIN_ACCOUNT, "--verify", path])
    root = ET.parse(path).getroot()
    items = root.findall("./channel/item")
    if len(items) != 1:
        raise ReleaseError("A release must contain exactly one appcast item.")
    item = items[0]
    enclosure = item.find("enclosure")
    version = item.find(f"{{{SPARKLE_XML}}}version")
    if (enclosure is None or version is None or version.text != build
            or enclosure.get("url") != origin.rstrip("/") + RELEASE_PATH + archive.name
            or enclosure.get("length") != str(archive.stat().st_size)):
        raise ReleaseError("The signed appcast does not describe the staged archive.")
    signature = enclosure.get(f"{{{SPARKLE_XML}}}edSignature", "")
    try:
        if len(base64.b64decode(signature, validate=True)) != 64:
            raise ValueError()
    except ValueError as error:
        raise ReleaseError("The update archive has no valid Ed25519 signature.") from error
    run([tool("sign_update"), "--account", KEYCHAIN_ACCOUNT, "--verify", archive, signature])


def publish(app, output, origin):
    parts = secure_url(origin)
    if parts.path not in ("", "/"):
        raise ReleaseError("Use an HTTPS origin without a path.")
    if output.exists():
        raise ReleaseError("The output directory exists; release folders are immutable.")
    if app.is_symlink() or not app.is_dir() or app.name != "TACTIX Meridian.app":
        raise ReleaseError("A local TACTIX Meridian.app bundle is required.")
    with (app / "Contents/Info.plist").open("rb") as file:
        info = plistlib.load(file)
    build, version = validate_bundle(info, origin)
    if public_key(keychain_public_key()) != public_key(PUBLIC_KEY.read_text()):
        raise ReleaseError("This Keychain signing key does not match the application's trust key.")
    run(["/usr/bin/codesign", "--verify", "--deep", "--strict", app])
    if not (app / "Contents/Frameworks/Sparkle.framework").is_dir():
        raise ReleaseError("The release does not embed Sparkle.")
    # Only the app enters the archive. No source tree, credentials or key files.
    output.parent.mkdir(parents=True, exist_ok=True)
    temporary = Path(tempfile.mkdtemp(prefix=".atlas-mac-release-", dir=output.parent))
    try:
        archive = temporary / f"Atlas-{build}.zip"
        run(["/usr/bin/ditto", "-c", "-k", "--sequesterRsrc", "--keepParent", app, archive])
        run([tool("generate_appcast"), "--account", KEYCHAIN_ACCOUNT,
             "--maximum-deltas", "0", "--download-url-prefix", origin.rstrip("/") + RELEASE_PATH,
             "-o", temporary / "appcast.xml", temporary])
        validate_appcast(temporary / "appcast.xml", archive, origin, build)
        # generate_appcast also creates caches/old-update directories. None are public.
        allowed = {"appcast.xml", archive.name}
        for entry in temporary.iterdir():
            if entry.name not in allowed:
                if entry.is_dir():
                    shutil.rmtree(entry)
                else:
                    entry.unlink()
        archive_hash = hashlib.sha256(archive.read_bytes()).hexdigest()
        temporary.rename(output)
        print(json.dumps({"artifact_directory": str(output), "appcast": str(output / "appcast.xml"),
                          "archive": str(output / archive.name), "public_key_path": str(PUBLIC_KEY),
                          "build": build, "version": version, "sha256": archive_hash}))
    finally:
        if temporary.exists():
            shutil.rmtree(temporary)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("init-key", help="Create/read Meridian’s Keychain key; save its public key only.")
    configure_parser = commands.add_parser("configure", help="Add pinned trust settings before code signing.")
    configure_parser.add_argument("info", type=Path)
    stage_parser = commands.add_parser("stage-framework")
    stage_parser.add_argument("app", type=Path)
    publish_parser = commands.add_parser("publish", help="Create a verified, public-only immutable release directory.")
    publish_parser.add_argument("--app", type=Path, required=True)
    publish_parser.add_argument("--output", type=Path, required=True)
    publish_parser.add_argument("--origin", required=True)
    args = parser.parse_args()
    try:
        if args.command == "init-key":
            init_key()
        elif args.command == "configure":
            configure(args.info)
        elif args.command == "stage-framework":
            stage_framework(args.app)
        else:
            publish(args.app.absolute(), args.output.absolute(), args.origin)
    except (ReleaseError, OSError, plistlib.InvalidFileException, ET.ParseError) as error:
        parser.exit(1, f"Mac update preparation failed: {error}\n")


if __name__ == "__main__":
    main()
