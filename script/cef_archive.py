#!/usr/bin/env python3
"""Verify and stage Atlas's pinned CEF dependency before making it available.

The digest belongs in the reviewed setup script. This helper does not discover
or trust a checksum downloaded alongside the archive. The completion marker is
a build-cache marker, not a substitute for app code signing or a tamper monitor.
"""

import argparse
import contextlib
import fcntl
import hashlib
import os
from pathlib import Path
import re
import shutil
import stat
import tarfile
import tempfile


MAXIMUM_MEMBERS = 20_000
MAXIMUM_EXPANDED_BYTES = 1_024 * 1_024 * 1_024
MARKER = ".atlas-verified-sha256"
REQUIRED_FILES = (
    "include/cef_version.h",
    "Release/Chromium Embedded Framework.framework/Chromium Embedded Framework",
)


class ArchiveError(ValueError):
    pass


@contextlib.contextmanager
def verified_stream(archive: Path, digest: str):
    if not re.fullmatch(r"[0-9a-f]{64}", digest):
        raise ArchiveError("A pinned SHA-256 digest is required.")
    descriptor = os.open(archive, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    with os.fdopen(descriptor, "rb") as stream:
        if not stat.S_ISREG(os.fstat(stream.fileno()).st_mode):
            raise ArchiveError("The CEF archive must be a regular file.")
        actual = hashlib.sha256()
        for chunk in iter(lambda: stream.read(1_024 * 1_024), b""):
            actual.update(chunk)
        if actual.hexdigest() != digest:
            raise ArchiveError("Chromium download SHA-256 did not match the pinned release.")
        stream.seek(0)
        yield stream


def validated_members(archive: tarfile.TarFile, folder: str):
    """Reject traversal, links, devices and oversized archives before extraction."""
    members, names, size = [], set(), 0
    for member in archive:
        name = member.name.rstrip("/")
        parts = name.split("/")
        if (not name or "\\" in name or "\0" in name
                or any(part in ("", ".", "..") for part in parts)
                or parts[0] != folder or name in names
                or not (member.isdir() or member.isreg())):
            raise ArchiveError("The CEF archive contains an unsupported path or file type.")
        names.add(name)
        size += member.size
        if member.size < 0 or size > MAXIMUM_EXPANDED_BYTES or len(members) >= MAXIMUM_MEMBERS:
            raise ArchiveError("The CEF archive exceeds its supported extraction limits.")
        members.append(member)
    if not members:
        raise ArchiveError("The CEF archive is empty.")
    return members


def required_files_present(folder: Path) -> bool:
    return all((folder / name).is_file() and not (folder / name).is_symlink()
               and (folder / name).stat().st_size > 0 for name in REQUIRED_FILES)


def install(archive: Path, cache: Path, folder: str, digest: str) -> bool:
    if not re.fullmatch(r"[A-Za-z0-9_+.-]{1,200}", folder) or folder in (".", ".."):
        raise ArchiveError("The CEF release folder is invalid.")
    cache.mkdir(parents=True, exist_ok=True)
    descriptor = os.open(cache / ".cef-install.lock", os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW, 0o600)
    with os.fdopen(descriptor, "r+b") as lock, verified_stream(archive, digest) as stream:
        fcntl.flock(lock, fcntl.LOCK_EX)
        target = cache / folder
        if target.is_symlink() or (target.exists() and not target.is_dir()):
            raise ArchiveError("The CEF cache destination must be its own directory.")
        marker = target / MARKER
        if (marker.is_file() and not marker.is_symlink()
                and marker.stat().st_size == 65 and marker.read_text() == digest + "\n"
                and required_files_present(target)):
            return False
        # Nothing is extracted over the working installation. Failed validation,
        # interruption or file collisions leave that installation untouched.
        with tempfile.TemporaryDirectory(prefix=".cef-stage-", dir=cache) as staging:
            stage = Path(staging)
            with tarfile.open(fileobj=stream, mode="r:bz2") as source:
                members = validated_members(source, folder)
                for member in members:
                    destination = stage / member.name
                    if member.isdir():
                        destination.mkdir(parents=True, exist_ok=True, mode=0o700)
                    else:
                        destination.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
                        reader = source.extractfile(member)
                        if reader is None:
                            raise ArchiveError("A CEF archive file could not be read.")
                        with reader, destination.open("xb") as writer:
                            shutil.copyfileobj(reader, writer, length=1_024 * 1_024)
                        destination.chmod(0o700 if member.mode & 0o111 else 0o600)
            prepared = stage / folder
            if not required_files_present(prepared):
                raise ArchiveError("The CEF archive is missing required engine files.")
            (prepared / MARKER).write_text(digest + "\n")
            (prepared / MARKER).chmod(0o600)
            previous = stage / "previous"
            if target.exists():
                target.rename(previous)
            try:
                prepared.rename(target)
            except BaseException:
                if previous.exists():
                    previous.rename(target)
                raise
        return True


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    verify = commands.add_parser("verify")
    verify.add_argument("archive", type=Path)
    verify.add_argument("sha256")
    prepare = commands.add_parser("install")
    prepare.add_argument("archive", type=Path)
    prepare.add_argument("cache", type=Path)
    prepare.add_argument("folder")
    prepare.add_argument("sha256")
    args = parser.parse_args()
    try:
        if args.command == "verify":
            with verified_stream(args.archive, args.sha256):
                pass
        else:
            install(args.archive, args.cache, args.folder, args.sha256)
    except (ArchiveError, OSError, tarfile.TarError, UnicodeError) as error:
        parser.exit(1, "CEF dependency verification failed: " + str(error) + "\n")


if __name__ == "__main__":
    main()
