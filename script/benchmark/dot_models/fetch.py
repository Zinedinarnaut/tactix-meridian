"""Get data files only from the benchmark's pinned model revision."""
from hashlib import sha256
from pathlib import Path
import argparse
import json
from urllib.request import urlopen

REPO = "mlx-community/NVIDIA-Nemotron-3-Nano-4B-OptiQ-4bit"
REV = "39743a393a81bf737f3bcdbc65cb3ae26223b65a"
WEIGHTS = "a01d6ccbfdcf0f098195f3c385047da247e022c6a5aa7eb3bf96662b2bb5171d"
FILES = ("chat_template.jinja", "config.json", "tokenizer_config.json", "generation_config.json",
         "model.safetensors.index.json", "tokenizer.json", "model.safetensors")
MODELS = {
    "4b": (REPO, REV, WEIGHTS, FILES),
    "9b": ("mlx-community/NVIDIA-Nemotron-Nano-9B-v2-4bits",
           "863ab70142ead81e0776777baf1225bfcea77816",
           "c741ac67e4ccd98abeea51bd0aa483c24327783722dc0100830800ee86a39d3a",
           ("special_tokens_map.json", *FILES[1:])),
}


def fetch(directory, model="4b"):
    repo, revision, weights, files = MODELS[model]
    directory.mkdir(mode=0o700, parents=True, exist_ok=False)
    for name in files:
        dest = directory / name
        with urlopen(f"https://huggingface.co/{repo}/resolve/{revision}/{name}", timeout=90) as response:
            with dest.open("xb") as output:
                digest = sha256()
                while chunk := response.read(1024**2):
                    digest.update(chunk)
                    output.write(chunk)
        if name.endswith(".json"):
            json.loads(dest.read_bytes())
        if name == "model.safetensors" and digest.hexdigest() != weights:
            dest.unlink()
            raise ValueError("Model download did not match the pinned weights")
        print(name, dest.stat().st_size, flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("new_directory", type=Path)
    parser.add_argument("--model", choices=MODELS, default="4b")
    args = parser.parse_args()
    fetch(args.new_directory, args.model)
