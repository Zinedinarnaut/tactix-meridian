"""Offline scoring tests. No model downloads, credentials or network requests."""
import csv
import json
from pathlib import Path
import re
import statistics
import unittest

from compare import TASKS, correct
from mlx_actions import history_for_template, limit_references
from try_local import display_text


class Checks(unittest.TestCase):
    def test_local_output(self):
        self.assertEqual(display_text("one\n\ttwo\x1b[31m\x9b"), "one\n\ttwo[31m")

    def test_extract(self):
        expected = TASKS[0][2]
        self.assertTrue(correct('{"closes":"18:55", "platform":4}', expected))
        self.assertFalse(correct('{"closes":"18:55", "platform":"4"}', expected))
        self.assertFalse(correct('{"closes":"19:55", "platform":4}', expected))
        self.assertFalse(correct('Platform 4', expected))

    def test_median(self):
        ordered = sorted([810, 125, 330, 115, 250, 140, 410, 220])
        self.assertTrue(correct(str(int(statistics.median(ordered[1:-1]))), TASKS[3][2]))
        self.assertFalse(correct('235 ms', TASKS[3][2]))

    def test_brief(self):
        brief = "- Launch on 12 May\n- Kai will fix audio\n- 47 of 48 passed"
        self.assertTrue(correct(brief, None))
        self.assertFalse(correct(brief.replace("47", "46"), None))
        self.assertFalse(correct(brief.replace("Kai", "Lee"), None))

    def test_ledger_limits(self):
        outcome = {"requirement_id": {"type":"string"}, "evidence": {"items":{"properties":{
            "observation_id":{"enum":["x","y"]}}}}}
        args = {"requirements":{"items":{"properties":outcome}}}
        option = {"properties":{"name":{"enum":["assess"]}, "arguments":{"properties":args}}}
        schema = {"properties":{"call":{"anyOf":[option]}}}
        limit_references(schema, [{"content": json.dumps({"context":{"requirements":[
            {"requirement_id":"r1"}]}})}])
        self.assertEqual(outcome["requirement_id"]["enum"], ["r1"])
        self.assertEqual(outcome["evidence"]["maxItems"], 2)
        self.assertEqual(args["requirements"]["minItems"], 1)
        self.assertEqual(args["requirements"]["maxItems"], 1)

    def test_prior_actions(self):
        messages = [{"role": "system", "content": "rules"},
                    {"role": "assistant", "content": '{"call":{}}'},
                    {"role": "user", "content": "observation"}]
        history = history_for_template(messages)
        self.assertEqual(history[0], messages[0])
        self.assertEqual(history[1]["content"], '<think></think>{"call":{}}')
        self.assertEqual(history[2], messages[2])
        self.assertEqual(messages[1]["content"], '{"call":{}}')
        self.assertEqual(history, history_for_template(history))

    def test_six_tasks_per_model(self):
        with Path(__file__).with_name("2026-12-21.csv").open() as f:
            results = list(csv.DictReader(f))
        self.assertEqual(len(results), 18)
        for model in {"nemotron-4b-direct", "nemotron-4b-thinking", "gpt-oss-120b-medium"}:
            rows = [r for r in results if r["configuration"] == model]
            self.assertEqual([r["task"] for r in rows], [t[0] for t in TASKS])
            for r in rows:
                self.assertLessEqual(int(r["first_ms"]), int(r["total_ms"]))

    def test_report_values(self):
        folder = Path(__file__).resolve().parent
        html = (folder.parents[2] / "Docs/Verification/DotNemotronM4.html").read_text()
        with (folder / "2026-12-21.csv").open() as f:
            rows = list(csv.DictReader(f))
        order = ["gpt-oss-120b-medium", "nemotron-4b-direct", "nemotron-4b-thinking"]
        columns = [[r for r in rows if r["configuration"] == name] for name in order]
        chart, tasks = html.split('<section aria-labelledby="checks-title">')
        tasks = tasks.split("</section>", 1)[0]
        for metric, field in [("first", "first_ms"), ("total", "total_ms")]:
            pattern = rf'class="{metric}" title="([\d.]+) ms"'
            self.assertEqual(list(map(float, re.findall(pattern, chart))),
                             [statistics.median(int(r[field]) for r in col) for col in columns])
            self.assertEqual(list(map(int, re.findall(pattern, tasks))),
                             [int(r[field]) for row in zip(*columns) for r in row])
        self.assertEqual(re.findall('<span class="(pass|fail)">', tasks),
                         ["pass" if r["passed"] == "True" else "fail" for row in zip(*columns) for r in row])

    def test_final_agent_attempts(self):
        from decimal import Decimal, ROUND_HALF_UP
        folder = Path(__file__).resolve().parent
        html = (folder.parents[2] / "Docs/Verification/DotNemotronM4.html").read_text()
        table = html.split('<table aria-labelledby="agent-title">', 1)[1].split("</table>", 1)[0]
        with (folder / "2026-12-21-agent.csv").open() as f:
            rows = list(csv.DictReader(f))
        selected = {(r["task"], r["configuration"]): r for r in rows}
        self.assertEqual(len(selected), 6)
        expected = []
        for task in ("word_count", "two_steps"):
            for config in ("gpt-oss-120b-low", "nemotron-4b-direct", "nemotron-4b-thinking"):
                row = selected[task, config]
                seconds = (Decimal(row["elapsed_ms"]) / 1000).quantize(Decimal("0.01"), rounding=ROUND_HALF_UP)
                expected.append(("Pass" if row["passed"] == "True" else "Fail", str(seconds)))
        self.assertEqual(re.findall(r'>(Pass|Fail)</span><small>([\d.]+) s</small>', table), expected)
