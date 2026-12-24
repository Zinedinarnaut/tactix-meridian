"""Collect Rust dependency license texts from the locked Cargo cache, offline."""
import collections
import json
from pathlib import Path
import subprocess

here = Path(__file__).resolve().parent
metadata = json.loads(subprocess.check_output(
    ["cargo", "metadata", "--locked", "--offline", "--format-version", "1",
     "--filter-platform", "aarch64-apple-darwin"], cwd=here))
dependencies = [p for p in metadata["packages"] if p["source"]]
roots = {p["name"]: Path(p["manifest_path"]).parent for p in dependencies}
licenses = collections.defaultdict(list)

for p in dependencies:
    name = p["name"]
    root = Path(p["manifest_path"]).parent
    label = name + " " + p["version"]
    if p["license"] == "MPL-2.0":
        assert label in (here / "NOTICE").read_text(), "Update MPL source locations"
        continue
    if name == "flatbuffers":
        # The crate ships its Apache-2.0 headers but omits the full text.
        text = (roots["serde"] / "LICENSE-APACHE").read_text()
        copyrights = {s.strip().lstrip("* ") for src in root.glob("src/*.rs")
                      for s in src.read_text().splitlines() if s.strip().startswith("* Copyright")}
        text = "\n".join(sorted(copyrights)) + "\n\n" + text
    elif name == "seahash":
        # Its Cargo manifest names the MIT license and authors. No LICENSE file.
        permission = (roots["psl"] / "LICENSE").read_text()
        authors = ", ".join(author.split(" <")[0] for author in p["authors"])
        text = "MIT License\n\nSeaHash authors: " + authors + "\n\n" + permission[permission.index("Permission is hereby"):]
    else:
        path = root / "LICENSE-MIT"
        if not path.exists():
            path = root / "LICENSE"
        text = path.read_text()
        for extra in ["LICENSE-UNICODE", "COPYRIGHT", "NOTICE"]:
            if (root / extra).is_file():
                text += "\n" + (root / extra).read_text()
    licenses["\n".join(line.rstrip() for line in text.strip().splitlines())].append(label)

with (here / "THIRD_PARTY.txt").open("w") as out:
    print("Atlas Shields · Rust dependency notices", file=out)
    print("MPL-2.0 components and source locations appear in the accompanying notice.", file=out)
    for text, packages in licenses.items():
        print("\n" + "=" * 72 + "\n" + ", ".join(packages) + "\n", file=out)
        print(text, file=out)
