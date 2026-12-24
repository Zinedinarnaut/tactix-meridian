"""Local dialog tests. Run without any model, network or profile."""
import json
import io
from pathlib import Path
from types import SimpleNamespace
from tempfile import TemporaryDirectory
import time
import unittest
from unittest.mock import Mock, patch

from compare import chat_prompt
from dialog import run
from dialog_cases import CASES, SYSTEM
from llama_dialog import local_server, read_stream, template
from try_local import recent_history


class Template:
    def __init__(self, v2):
        self.v2 = v2

    def apply_chat_template(self, messages, tokenize, add_generation_prompt, enable_thinking):
        self.prompt_text = messages[-1]["content"]
        active = "/no_think" not in self.prompt_text if self.v2 else enable_thinking
        return "<think>\n" if active else "<think></think>"

    def decode(self, tokens, **kwargs):
        return tokens


class DialogTests(unittest.TestCase):
    def test_windows_startup_requires_layer_trace(self):
        listed = SimpleNamespace(stdout=b"Vulkan0: NVIDIA GeForce RTX 5060 Ti (16302 MiB)\n")
        proc = Mock(stdout=io.BytesIO(b"load_tensors: offloaded 57/57 layers to GPU\n"))
        proc.poll.return_value = None
        with TemporaryDirectory() as directory, \
                patch("llama_dialog.subprocess.run", return_value=listed), \
                patch("llama_dialog.subprocess.Popen", return_value=proc) as launch, \
                patch("llama_dialog.Engine.ready", return_value=True), patch("builtins.print"):
            with local_server(__file__, __file__, Path(directory)) as (_, info):
                self.assertEqual(info["gpu_layers"], 57)
                args = launch.call_args.args[0]
                self.assertEqual(args[args.index("--verbosity") + 1], "4")
                self.assertEqual(args[args.index("--host") + 1], "127.0.0.1")
            proc.terminate.assert_called_once()

    def test_windows_prompts(self):
        prefix = f"<SPECIAL_10>System\n{SYSTEM}\n<SPECIAL_11>User\nHello\n"
        self.assertEqual(template(["Hello"], True), prefix + "<SPECIAL_11>Assistant\n<think>\n")
        self.assertEqual(template(["Hello", "Hi", "More"], False),
                         prefix + "<SPECIAL_11>Assistant\nHi\n<SPECIAL_12>\n"
                         "<SPECIAL_11>User\nMore\n<SPECIAL_11>Assistant\n<think></think>")

    def test_windows_visible_reply(self):
        def generate(parts, stop="eos"):
            events = [dict(content=x) for x in parts] + [dict(content="", stop=True, stop_type=stop)]
            return read_stream([b"data: " + json.dumps(e).encode() for e in events], time.monotonic(), True)

        self.assertEqual(generate(["discard", "</thi", "nk> ", "OK"])["answer"], "OK")
        self.assertEqual(generate(["discard", "</thi"])["answer"], "")
        self.assertEqual(generate(["discard", "</think>partial"], "limit")["answer"], "")

    def test_template_switch(self):
        for version in (False, True):
            for thinking in (False, True):
                tokenizer = Template(version)
                question = [{"role": "user", "content": "Hello"}]
                _, active = chat_prompt(tokenizer, question, thinking, version)
                self.assertEqual(thinking, active)
                self.assertEqual(question[0]["content"], "Hello")
                self.assertEqual("/no_think" in tokenizer.prompt_text, version and not thinking)

    def test_bounded_history(self):
        history = [
            {"role": "user", "content": "First"},
            {"role": "assistant", "content": "🎉"},
            {"role": "user", "content": "Second"},
            {"role": "assistant", "content": "OK"},
        ]
        self.assertEqual(recent_history(history, 16), history[2:])
        self.assertEqual(recent_history(history, 7), [])

    def test_followup_and_isolation(self):
        class Engine:
            def __init__(self):
                self.calls = []

            def ask(self, history, **kwargs):
                self.calls.append(history.copy())
                return f"visible {len(self.calls)}", {"finish": "stop"}

        engine = Engine()
        self.assertEqual(len(list(run(engine))), len(CASES) * 2)
        for i, case in enumerate(CASES):
            first, second = engine.calls[i*2:i*2+2]
            self.assertEqual([m["content"] for m in first], [SYSTEM, case["turns"][0]])
            self.assertEqual(second[:-2], first)
            self.assertEqual(second[-2], {"role": "assistant", "content": f"visible {i*2+1}"})
            self.assertEqual(second[-1]["content"], case["turns"][1])

    def test_truncated_answer_not_reused(self):
        class Engine:
            def ask(self, history, **kwargs):
                return "unfinished", {"finish": "length"}

        rows = list(run(Engine()))
        self.assertEqual(len(rows), len(CASES))
        self.assertTrue(all(row["answer"] == "" and row["turn"] == 1 for row in rows))
