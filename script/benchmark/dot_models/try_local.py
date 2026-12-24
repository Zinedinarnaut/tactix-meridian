"""Try a prompt on the downloaded model. No tools, history, or hosted fallback."""
import argparse
from pathlib import Path
import unicodedata

from compare import Local
from dialog_cases import SYSTEM


def display_text(text):
    return "".join(ch for ch in text if ch in "\n\t" or unicodedata.category(ch) != "Cc")


def recent_history(history, byte_limit=8000):
    # Only drop complete pairs so a leftover answer never starts a chat.
    while history and sum(len(m["content"].encode()) for m in history) > byte_limit:
        history = history[2:]
    return history


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("model", type=Path)
    parser.add_argument("--direct", action="store_true", help="Turn off reasoning")
    parser.add_argument("--chat", action="store_true", help="Keep a short conversation in memory until exit")
    args = parser.parse_args()
    if not (args.model / "model.safetensors").is_file():
        parser.error("Select the folder containing the downloaded weights.")
    model = Local(args.model)
    model.mx.set_cache_limit(256 * 1024**2)
    print(f"{model.name} · Local on this Mac")
    print("Recent turns stay in memory. Type /clear to start fresh." if args.chat else "Each prompt starts fresh.")
    print("Press Return on an empty line to quit.")
    history = []
    while True:
        try:
            prompt = input("\nYou > ").strip()
            if not prompt:
                return
            if args.chat and prompt == "/clear":
                history.clear()
                print("New conversation")
                continue
            if len(prompt.encode()) > 4000:
                print("Try a shorter prompt (4,000 bytes or fewer).")
                continue
            user = {"role": "user", "content": prompt}
            messages = [{"role": "system", "content": SYSTEM}, *history, user] if args.chat else [user]
            answer, stats = model.ask(messages, thinking=not args.direct)
            if stats["finish"] != "stop" or not answer.strip():
                print("No complete answer within the generation limit.")
            else:
                answer = display_text(answer.strip())
                print("\n" + answer)
                if args.chat:
                    history = recent_history([*history, user, {"role": "assistant", "content": answer}])
            print(f'\n{stats["total_ms"] / 1000:.2f} s · {stats["decode_tps"]:.1f} tokens/s')
        except (EOFError, KeyboardInterrupt):
            return


if __name__ == "__main__":
    main()
