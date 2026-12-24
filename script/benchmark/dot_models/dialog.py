"""Compare synthetic two-turn conversations locally. No external calls or real chats."""
import argparse
from pathlib import Path

from compare import Local, emit
from dialog_cases import CASES, SYSTEM
from try_local import display_text


def run(engine, thinking=False):
    for sample in CASES:
        history = [{"role": "system", "content": SYSTEM}]
        for index, prompt in enumerate(sample["turns"], 1):
            history.append({"role": "user", "content": prompt})
            response, stats = engine.ask(history, thinking=thinking, limit=768)
            answer = display_text(response.strip()) if stats["finish"] == "stop" else ""
            yield dict(case=sample["id"], turn=index, answer=answer, **stats)
            if not answer:
                break
            history.append({"role": "assistant", "content": answer})


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("model", type=Path)
    parser.add_argument("--thinking", action="store_true")
    args = parser.parse_args()
    model = Local(args.model)
    model.mx.set_cache_limit(256 * 1024**2)
    emit(model=model.name, thinking=args.thinking, **model.load)
    for record in run(model, args.thinking):
        emit(**record)
