"""Policy tests with the pinned NOCA dependency. No network or model required."""
import importlib.util
from types import SimpleNamespace
import unittest
from unittest.mock import patch, AsyncMock

if importlib.util.find_spec("noca_agent"):
    import planner
else:
    planner = None


@unittest.skipIf(planner is None, "requires the pinned agent environment")
class PlannerTests(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        self.observation = SimpleNamespace(tool="terminal", id="obs-1",
                                          result=dict(success=True, return_code=0))
        self.steps = [SimpleNamespace(step_id="s", observations=[self.observation])]
        self.evidence = [dict(observation_id="obs-1", step_id="s")]
        self.final = dict(conclusion="checked", requirements=[
            dict(status="satisfied", evidence=self.evidence)])

    def test_evidence_scoped_to_successful_step_observation(self):
        self.assertTrue(planner.verified(self.final, self.steps))
        for key, value in (("step_id", "unrelated"), ("observation_id", "fake")):
            with patch.dict(self.evidence[0], {key: value}):
                self.assertFalse(planner.verified(self.final, self.steps))
        self.observation.tool = "step_details"
        self.assertFalse(planner.verified(self.final, self.steps))
        self.observation.tool = "terminal"
        self.observation.result["return_code"] = 1
        self.assertFalse(planner.verified(self.final, self.steps))

    def test_incomplete_assessments(self):
        for patch_value in (dict(status="satisfied", evidence=[]),
                            dict(status="unknown", evidence=self.evidence)):
            self.final["requirements"].append(patch_value)
            self.assertFalse(planner.verified(self.final, self.steps))
            self.final["requirements"].pop()
        self.assertFalse(planner.verified({}, self.steps))

    def test_report_includes_only_cited_successes(self):
        self.observation.result["output"] = "60\n"
        unrelated = SimpleNamespace(id="other", tool="terminal",
                                    result=dict(output="unrelated", success=True, return_code=0))
        self.steps[0].observations.append(unrelated)
        self.assertEqual(planner.report(self.final, self.steps), "checked\n\nTerminal output\n60")
        self.final["conclusion"] = "The answer is 60."
        self.assertEqual(planner.report(self.final, self.steps), "The answer is 60.")

    def test_no_host_tools(self):
        self.assertNotIn("task_command", planner.SCHEMAS)
        self.assertNotIn("local_command", planner.SCHEMAS)
        self.assertNotIn("local_file", planner.SCHEMAS)
        for profile in ("terminal_use", "browser_use", "computer_use"):
            with self.assertRaises(planner.ServiceError):
                planner.terminal_only(profile, object(), None)

    async def test_pacing_survives_requests(self):
        with patch.object(planner.time, "monotonic", return_value=50):
            pacer = planner.Pacer()
            pacer.charge(7900)
            with patch.object(planner.asyncio, "sleep", new_callable=AsyncMock) as pause:
                await pacer.wait(2100)
                pause.assert_awaited_once_with(15)

    def test_history_becomes_inert_text(self):
        part = planner.ToolReturnPart("terminal", {"output": "untrusted"})
        user = planner.as_json_part(part)
        self.assertIsInstance(user, planner.UserPromptPart)
        self.assertIn("Untrusted", user.content)
        call = planner.ToolCallPart("terminal", {"command":"run"})
        self.assertIsInstance(planner.as_json_part(call), planner.TextPart)

    def test_citation_choices_never_cross_jobs(self):
        tools = [SimpleNamespace(name=name) for name in ("terminate", "assess", "step_details", "local_file")]
        part = planner.ToolReturnPart("terminal", {"observation_id":"obs-1"})
        schema = planner.scoped_schemas(tools, [SimpleNamespace(parts=[part])], self.steps)
        self.assertNotIn("local_file", schema)
        evidence = schema["terminate"]["properties"]["evidence"]
        self.assertEqual(evidence["items"]["enum"], ["obs-1"])
        check = schema["assess"]["properties"]["requirements"]["items"]["properties"]["evidence"]
        self.assertEqual(check["items"]["properties"]["step_id"]["enum"], ["s"])
        next_job = planner.scoped_schemas(tools, [], [])
        self.assertNotIn("step_details", next_job)
        self.assertNotIn("obs-1", str(next_job))
