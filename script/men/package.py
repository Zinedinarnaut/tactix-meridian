#!/usr/bin/env python3
"""Bundle MEN gateway sources and cached Cargo dependencies for an offline build."""

import argparse
import gzip
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tarfile
import tempfile

ROOT = Path(__file__).resolve().parents[2]
ARCHIVE = "men-gateway-src.tar.gz"
INSTALLER = "install-gateway.sh"

# List individual files, never walk the checkout. Build products, pairings,
# gateway configuration and per-machine Cargo settings belong outside the tar.
SOURCES = {
    "atlas-men": (
        "Cargo.toml", "Cargo.lock", "atlas-men.service", "atlas-men-relay.service",
        "src/benchmark.rs", "src/control.rs", "src/gateway.rs", "src/main.rs",
        "src/mesh.rs", "src/optimizer.rs", "src/probe.rs", "src/proxy.rs", "src/shields.rs", "src/receipts.rs",
        "src/relay.rs", "src/relay_tests.rs", "src/route_tests.rs", "src/transport.rs", "src/wire.rs",
    ),
    "atlas-zero": (
        "Cargo.toml", "Cargo.lock", "LICENSE", "NOTICE",
        "src/hex.rs", "src/lib.rs", "src/main.rs", "src/route.rs",
        "src/program.rs", "src/program/check.rs", "src/program/decode.rs",
        "src/project.rs", "src/project/cases.rs", "src/project/storage.rs",
    ),
}

VENDOR_CONFIG = b'''[source.crates-io]
replace-with = "vendored-sources"

[source.vendored-sources]
directory = "vendor"
'''


def source_files(stage):
    sources = {Path(crate, name): ROOT / "Rust" / crate / name
               for crate, files in SOURCES.items() for name in files}
    sources[Path(INSTALLER)] = ROOT / "script" / "men" / INSTALLER
    sources[Path("install-relay.sh")] = ROOT / "script" / "men" / "install-relay.sh"
    for name, src in sources.items():
        if not src.is_file() or src.resolve() != src:
            raise ValueError(f"Missing or linked source file: {name}")
        dest = stage / name
        dest.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(src, dest)
    return list(sources)


def vendor_files(stage):
    proc = subprocess.run(
        ["cargo", "vendor", "--locked", "--offline", "--manifest-path",
         "atlas-men/Cargo.toml", "vendor"],
        cwd=stage, capture_output=True, env={**os.environ, "CARGO_NET_OFFLINE": "true"},
    )
    if proc.returncode:
        raise ValueError("Offline vendoring failed. Check the Cargo cache and atlas-men lockfile.")
    # Reject extra source replacements, absolute paths and local configuration.
    if proc.stdout.strip() != VENDOR_CONFIG.strip():
        raise ValueError("Unexpected Cargo vendor configuration")
    config = Path(".cargo/config.toml")
    (stage / config).parent.mkdir()
    (stage / config).write_bytes(proc.stdout.strip() + b"\n\n[net]\noffline = true\n")

    lock = (stage / "atlas-men/Cargo.lock").read_text(encoding="utf-8")
    expected = set(re.findall(r'^checksum = "([0-9a-f]{64})"$', lock, re.M))
    files = [config]
    for crate in (stage / "vendor").iterdir():
        if not crate.is_dir() or crate.is_symlink():
            raise ValueError("Unexpected Cargo vendor entry")
        manifest = crate / ".cargo-checksum.json"
        if manifest.is_symlink():
            raise ValueError("Linked crate metadata")
        hashes = json.loads(manifest.read_bytes())
        if hashes["package"] not in expected:
            raise ValueError(f"Unexpected vendored crate: {crate.name}")
        expected.remove(hashes["package"])
        files.append(manifest.relative_to(stage))
        # Only package the regular files listed in Cargo's checksum manifest.
        for name, digest in hashes["files"].items():
            path = crate / name
            if (not path.is_relative_to(crate) or ".." in path.parts
                    or not path.is_file() or path.resolve() != path
                    or hashlib.sha256(path.read_bytes()).hexdigest() != digest):
                raise ValueError(f"Invalid vendored file in {crate.name}")
            files.append(path.relative_to(stage))
    if expected:
        raise ValueError("Missing locked dependencies in vendor directory")
    return files


def write_archive(stage, files, path):
    # Rebuild headers rather than inheriting machine paths, user IDs, xattrs,
    # executable bits or modification times. Suppress the gzip filename too.
    with path.open("xb") as raw, gzip.GzipFile(
        filename="", mode="wb", fileobj=raw, compresslevel=6, mtime=0,
    ) as gz, tarfile.open(fileobj=gz, mode="w|") as tar:
        for name in sorted(files):
            info = tarfile.TarInfo(name.as_posix())
            info.mode = 0o755 if info.name == INSTALLER else 0o644
            with (stage / name).open("rb") as src:
                info.size = os.fstat(src.fileno()).st_size
                tar.addfile(info, src)


def package(output):
    if output.is_symlink():
        raise ValueError("Output directory must not be a symlink")
    output.mkdir(mode=0o700, parents=True, exist_ok=True)
    if any(output.iterdir()):
        raise ValueError("Expected an empty or missing output directory")

    with tempfile.TemporaryDirectory() as scratch, tempfile.TemporaryDirectory(dir=output) as tmp:
        stage = Path(scratch).resolve()
        files = source_files(stage) + vendor_files(stage)
        archive = Path(tmp, ARCHIVE)
        write_archive(stage, files, archive)
        sha = hashlib.sha256()
        with archive.open("rb") as src:
            for chunk in iter(lambda: src.read(1024 * 1024), b""):
                sha.update(chunk)
        line = f"{sha.hexdigest()}  {ARCHIVE}\n"
        sums = Path(tmp, "SHA256SUMS")
        sums.write_text(line, encoding="ascii")
        # Same-filesystem hard links publish complete files with no overwrite.
        os.link(archive, output / ARCHIVE)
        os.link(sums, output / sums.name)
    print(line, end="")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path, help="Empty or missing output directory")
    try:
        package(parser.parse_args().output)
    except (OSError, ValueError, KeyError) as exc:
        parser.exit(1, f"Packaging failed: {exc}\n")
