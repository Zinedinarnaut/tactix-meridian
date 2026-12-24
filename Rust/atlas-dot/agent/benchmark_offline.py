"""Measure the Pi pipeline with fixed model responses and a real isolated terminal.

Use an unprivileged member of atlas-noca-link. No account, key, HTTP or provider.
Run only on the installed worker, using its isolated Python interpreter.
"""
import asyncio
from functools import partial
import json
import os
from pathlib import Path
import statistics
import sys
import tempfile
import time
from unittest.mock import patch

os.chdir("/opt/atlas-noca")
sys.path.insert(0, "/opt/atlas-noca")
import httpx2
import planner


class ScriptedModel:
    def __init__(self):
        self.turn = 0
        self.citations = []

    def __call__(self, request):
        data = json.loads(request.content)
        self.turn += 1
        if self.turn == 1:
            name, args = "propose_plan", dict(steps=[
                dict(id="write", profile="terminal_use", description="Write and check two rows",
                     dependencies=[], reuse=False),
                dict(id="sum", profile="terminal_use", description="Read and total two rows in Python",
                     dependencies=["write"], reuse=False)], requirements=["Produce a verified sum"])
        elif self.turn in (2, 4):
            command = ("printf '43\\n17\\n' > check.txt && sort -n check.txt" if self.turn == 2 else
                       """python3 -c 'print(sum(map(int,open("check.txt"))))'""")
            name, args = "terminal", dict(command="run", shell_command=command)
        elif self.turn in (3, 5):
            result = json.loads(data["messages"][-1]["content"].split("\n", 1)[1])
            observation = result["observation_id"]
            output = result["result"]["output"].strip()
            assert result["result"]["return_code"] == 0
            assert output == ("17\n43" if self.turn == 3 else "60")
            self.citations.append(dict(step_id="write" if self.turn == 3 else "sum", observation_id=observation))
            name, args = "terminate", dict(status="completed", conclusion=output, evidence=[observation])
        elif self.turn == 6:
            context = json.loads(data["messages"][-1]["content"])["context"]
            name, args = "assess", dict(conclusion="60", requirements=[
                dict(requirement_id=item["requirement_id"], status="satisfied",
                     reason="Verified the two rows and sum.", evidence=self.citations)
                for item in context["requirements"]])
        else:
            raise AssertionError("Unexpected request")
        assert name in str(data["response_format"])
        content = json.dumps(dict(call=dict(name=name, arguments=args)))
        return httpx2.Response(200, json=dict(id="fixture", object="chat.completion", created=1,
            model="fixture", choices=[dict(index=0, message=dict(role="assistant", content=content),
                                           finish_reason="stop")],
            usage=dict(prompt_tokens=0, completion_tokens=0, total_tokens=0)))


async def main():
    assert os.getuid() != 0
    samples = []
    with tempfile.TemporaryDirectory() as state:
        os.environ["CREDENTIALS_DIRECTORY"] = state
        Path(state, "groq").write_text("offline-test-no-key")
        for _ in range(5):
            model = ScriptedModel()
            configured = partial(planner.executor.configured_model, transport=httpx2.MockTransport(model))
            with patch.object(planner.executor, "configured_model", configured):
                start = time.monotonic()
                success, result, counts = await planner.run("Write the numbers 43 and 17, then read and total them.")
                elapsed = time.monotonic() - start
            assert success and "60" in result and counts["verified"] == 2 and model.turn == 6, counts
            samples.append(round(1000 * elapsed, 1))
    print(json.dumps(dict(inference="simulated", samples_ms=samples, median_ms=statistics.median(samples))))


if __name__ == "__main__":
    asyncio.run(main())
