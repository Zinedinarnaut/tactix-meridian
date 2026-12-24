#!/usr/bin/env python3
"""Opt-in signing preflight for TACTIX Meridian's Apple-managed website passkey capability."""
import argparse
from datetime import datetime, timezone
import hashlib
import os
from pathlib import Path
import plistlib
import re
import subprocess
import tempfile

BUNDLE_ID = "com.ziz.native-atlas"
CAPABILITY = "com.apple.developer.web-browser.public-key-credential"
APP_ID = "com.apple.application-identifier"
TEAM_ID = "com.apple.developer.team-identifier"
MAX_PROFILE_BYTES = 4 * 1024 * 1024


class SigningError(Exception):
    pass


def require(condition, message):
    if not condition:
        raise SigningError(message)


def command(*args, input_bytes=None):
    try:
        return subprocess.run(args, input=input_bytes, capture_output=True, check=True)
    except subprocess.CalledProcessError as error:
        raise SigningError(f"{Path(args[0]).name} could not complete passkey signing.") from error


def identity_in_profile(profile, team, identity, identities, now):
    require(re.fullmatch(r"[A-Z0-9]{10}", team), "Supply the Apple team ID that received the capability.")
    require(profile.get("Platform") == ["OSX"], "The profile must be for macOS.")
    require(profile.get("TeamIdentifier") == [team], "The profile belongs to a different Apple team.")
    entitlements = profile.get("Entitlements")
    require(isinstance(entitlements, dict) and entitlements.get(TEAM_ID) == team,
            "The profile's team entitlement does not match.")
    prefixes = profile.get("ApplicationIdentifierPrefix")
    identifier = entitlements.get(APP_ID)
    require(isinstance(prefixes, list) and any(
        isinstance(prefix, str) and re.fullmatch(r"[A-Z0-9]{10}", prefix)
        and identifier == f"{prefix}.{BUNDLE_ID}" for prefix in prefixes
    ), "The profile needs the exact macOS TACTIX Meridian App ID.")
    require(entitlements.get(CAPABILITY) is True, "The profile does not authorize website passkeys.")

    expiry = profile.get("ExpirationDate")
    created = profile.get("CreationDate")
    require(isinstance(expiry, datetime) and isinstance(created, datetime)
            and created.replace(tzinfo=timezone.utc) <= now < expiry.replace(tzinfo=timezone.utc),
            "The provisioning profile is expired or not yet valid.")
    require(identity and identity != "-", "Website passkeys require a named or fingerprinted Apple signing identity.")
    matches = set(re.findall(r'^\s*\d+\) ([A-Fa-f0-9]{40}) "([^"\r\n]+)"\s*$', identities, re.MULTILINE))
    matches = {fingerprint.upper() for fingerprint, name in matches
               if identity == name or identity.upper() == fingerprint.upper()}
    require(len(matches) == 1, "Choose one valid signing identity by its full name or certificate fingerprint.")
    fingerprint = matches.pop()
    certificates = profile.get("DeveloperCertificates")
    require(isinstance(certificates, list), "The profile has no permitted signing certificates.")
    certificate = next((cert for cert in certificates if isinstance(cert, bytes)
                        and hashlib.sha1(cert).hexdigest().upper() == fingerprint), None)
    require(certificate is not None, "The signing certificate does not belong to the profile.")
    claims = {APP_ID: identifier, TEAM_ID: team, CAPABILITY: True}
    return fingerprint, certificate, claims


def preflight(path, team, identity):
    require(path.is_file(), "Choose an Apple provisioning profile file.")
    with path.open("rb") as profile_file:
        raw = profile_file.read(MAX_PROFILE_BYTES + 1)
    require(0 < len(raw) <= MAX_PROFILE_BYTES, "Choose an Apple provisioning profile file.")
    # Decode and retain the same bytes that will later be sealed into the bundle.
    with tempfile.TemporaryDirectory(prefix="atlas-passkey-profile-") as temporary:
        snapshot = Path(temporary) / "Atlas.provisionprofile"
        snapshot.write_bytes(raw)
        payload = command("/usr/bin/security", "cms", "-D", "-i", str(snapshot)).stdout
    profile = plistlib.loads(payload)
    require(isinstance(profile, dict), "The provisioning profile could not be read.")
    identities = command("/usr/bin/security", "find-identity", "-v", "-p", "codesigning").stdout.decode()
    fingerprint, certificate, claims = identity_in_profile(profile, team, identity, identities, datetime.now(timezone.utc))
    subject = command("/usr/bin/openssl", "x509", "-inform", "DER", "-noout", "-subject", "-nameopt", "RFC2253",
                      input_bytes=certificate).stdout.decode().strip().removeprefix("subject=").lstrip()
    require(f"OU={team}" in re.split(r"(?<!\\),", subject), "The Apple signing certificate belongs to a different team.")
    return raw, fingerprint, claims


def sign_bundle(app, profile_bytes, identity, claims):
    contents = app / "Contents"
    info = plistlib.loads((contents / "Info.plist").read_bytes())
    require(isinstance(info, dict) and info.get("CFBundleIdentifier") == BUNDLE_ID,
            "The signing target must be the TACTIX Meridian Mac app.")
    with tempfile.TemporaryDirectory(prefix="atlas-passkey-sign-") as temporary:
        entitlements = Path(temporary) / "entitlements.plist"
        entitlements.write_bytes(plistlib.dumps(claims))
        # Retain the existing helper/framework signing behavior without passing
        # the managed entitlement to any nested code.
        command("/usr/bin/codesign", "--force", "--deep", "--sign", identity, str(app))
        descriptor, profile_path = tempfile.mkstemp(prefix=".atlas-profile-", dir=contents)
        try:
            with os.fdopen(descriptor, "wb") as profile:
                profile.write(profile_bytes)
                os.fchmod(profile.fileno(), 0o644)
            os.replace(profile_path, contents / "embedded.provisionprofile")
        finally:
            Path(profile_path).unlink(missing_ok=True)
        command("/usr/bin/codesign", "--force", "--sign", identity,
                "--entitlements", str(entitlements), "--generate-entitlement-der", str(app))
    command("/usr/bin/codesign", "--verify", "--deep", "--strict", str(app))
    signed = command("/usr/bin/codesign", "-d", "--xml", "--entitlements", "-", str(app)).stdout
    require(plistlib.loads(signed) == claims, "The signed TACTIX Meridian entitlements differ from the authorized claims.")
    details = command("/usr/bin/codesign", "-dvv", str(app)).stderr.decode()
    require(f"TeamIdentifier={claims[TEAM_ID]}" in details.splitlines(), "The signed TACTIX Meridian team does not match.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--profile", type=Path, required=True)
    parser.add_argument("--team", required=True)
    parser.add_argument("--identity", required=True)
    parser.add_argument("--app", type=Path, help="Sign this staged bundle after profile preflight.")
    args = parser.parse_args()
    try:
        profile, identity, claims = preflight(args.profile, args.team, args.identity)
        if args.app is not None:
            sign_bundle(args.app, profile, identity, claims)
    except SigningError as error:
        parser.exit(1, f"{error}\n")
    except (OSError, ValueError, UnicodeError, plistlib.InvalidFileException):
        parser.exit(1, "The explicit TACTIX Meridian website passkey signing input could not be read.\n")


if __name__ == "__main__":
    main()
