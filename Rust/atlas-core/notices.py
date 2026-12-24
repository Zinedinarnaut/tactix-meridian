"""Generate the Mac Rust core's dependency notices from the locked Cargo cache."""
import collections
import json
from pathlib import Path
import subprocess

root = Path(__file__).resolve().parent
metadata = json.loads(subprocess.check_output(
    ["cargo", "metadata", "--locked", "--offline", "--format-version", "1",
     "--filter-platform", "aarch64-apple-darwin"], cwd=root))
packages = [p for p in metadata["packages"] if p["source"]]
rig = next(p for p in packages if p["name"] == "rig-core")
licenses = collections.defaultdict(list)


def commit(folder):
    return json.loads((folder / ".cargo_vcs_info.json").read_text())["git"]["sha1"]


for package in packages:
    name = package["name"]
    folder = Path(package["manifest_path"]).parent
    if name == "rig-http":
        # Both crates ship from the same workspace. Only rig-core includes the MIT text.
        core = Path(rig["manifest_path"]).parent
        assert commit(folder) == commit(core) and package["license"] == rig["license"]
        folder = core
    assert "MIT" in package["license"] or package["license"] == "Unicode-3.0", name
    path = folder / "LICENSE-MIT"
    if not path.exists():
        path = folder / "LICENSE"
    text = path.read_text()
    for extra in ("LICENSE-UNICODE", "COPYRIGHT", "NOTICE"):
        if (folder / extra).is_file():
            text += "\n" + (folder / extra).read_text()
    cleaned = "\n".join(line.rstrip() for line in text.strip().splitlines())
    licenses[cleaned].append(name + " " + package["version"])

with (root / "LICENSE.rig").open("w") as out:
    print("Atlas Core · Rig and Rust dependency licenses", file=out)
    print("https://github.com/0xPlaygrounds/rig", file=out)
    for text, names in sorted(licenses.items(), key=lambda row: not row[1][0].startswith("rig-")):
        print("\n" + "=" * 72 + "\n" + ", ".join(names) + "\n", file=out)
        print(text, file=out)
