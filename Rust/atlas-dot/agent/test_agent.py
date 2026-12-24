"""Exercise Dot's task queue without a model, terminal or live service."""
import asyncio
from contextlib import redirect_stdout
import io
import json
from types import SimpleNamespace
import unittest
from unittest.mock import AsyncMock, Mock, patch
from uuid import UUID

if __package__:
    from . import broker
else:
    import broker


OWNER = "a" * 64
OTHER = "b" * 64


class QueueTests(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        self.log = self.enterContext(redirect_stdout(io.StringIO()))
        self.now = 1000.0
        # Leave asyncio's monotonic clock untouched.
        self.enterContext(patch.object(broker, "time", SimpleNamespace(monotonic=lambda: self.now)))
        self.run_task = AsyncMock(return_value=(True, "verified result", {"actions": 1}))
        self.queue = broker.Queue(self.run_task)

    def start(self, task="private test task", owner=OWNER):
        return self.queue.dispatch({"op": "start", "owner": owner, "task": task})

    def lookup(self, job_id, op="status", owner=OWNER):
        return self.queue.dispatch({"op": op, "owner": owner, "id": job_id})

    async def finish(self, job_id):
        await asyncio.wait_for(self.queue.jobs[job_id].worker, 2)
        return self.lookup(job_id)

    async def test_owner_isolation_and_completed_receipts(self):
        receipt = self.start()
        job_id = receipt["id"]
        self.assertEqual(str(UUID(job_id)), job_id)
        self.assertEqual(receipt, {"id": job_id, "status": "queued", "output": ""})
        for op in ("status", "cancel"):
            self.assertEqual(self.lookup(job_id, op, OTHER), {"error": "missing"})
        finished = await self.finish(job_id)
        self.run_task.assert_awaited_once_with("private test task")
        self.assertEqual(finished, {"id": job_id, "status": "succeeded", "output": "verified result"})
        self.assertEqual(self.lookup(job_id, "cancel"), finished)
        self.assertEqual(self.lookup(job_id, owner=OTHER), {"error": "missing"})
        self.assertEqual(json.loads(self.log.getvalue()), {"actions": 1, "ms": 0, "status": "succeeded"})

    async def test_rejects_bad_packets_before_admission(self):
        good = dict(op="start", owner=OWNER, task="test")
        for packet in [
            None, [], {}, {"op": "start", "owner": OWNER},
            dict(good, op="run"), dict(good, command="unexpected"),
            dict(good, id="unexpected"), dict(good, owner="A" * 64),
            dict(good, owner=OTHER[:-1]), dict(good, owner=None),
            dict(op="status", owner=OWNER, id=42),
            dict(op="cancel", owner=OWNER, id="x", task="unexpected"),
        ]:
            self.assertEqual(self.queue.dispatch(packet), {"error": "invalid"})
        for task in (None, 1, "", " \n\t", "a\0b", "a\x1bb", "a\x7f", "a\x85", "🦀" * 751):
            self.assertEqual(self.start(task), {"error": "invalid"})
        self.assertFalse(self.queue.jobs)
        self.run_task.assert_not_called()
        prompt = "🦀" * 749 + "x\t\r\n"
        await self.finish(self.start(prompt)["id"])
        self.run_task.assert_awaited_once_with(prompt)

    async def test_queue_capacity_and_expiry_boundary(self):
        ids = []
        for _ in range(32):
            ids.append(self.start()["id"])
            await self.finish(ids[-1])
        self.now += broker.TTL - 1
        self.assertEqual(self.start(owner=OTHER), {"error": "busy"})
        self.assertEqual(self.lookup(ids[0])["status"], "succeeded")
        self.now += 1
        self.assertEqual(self.lookup(ids[0]), {"error": "missing"})
        self.assertFalse(self.queue.jobs)
        await self.finish(self.start(owner=OTHER)["id"])

    async def test_cancel_before_execution_and_reuse_slot(self):
        job_id = self.start()["id"]
        self.assertEqual(self.start(owner=OTHER), {"error": "busy"})
        self.assertEqual(self.lookup(job_id, "cancel")["status"], "cancelled")
        with self.assertRaises(asyncio.CancelledError):
            await self.finish(job_id)
        self.run_task.assert_not_called()
        await self.finish(self.start(owner=OTHER)["id"])
        self.run_task.assert_awaited_once()

    async def test_cancel_running_job_discards_late_result(self):
        entered = asyncio.Event()

        async def run(_):
            entered.set()
            try:
                await asyncio.Future()
            except asyncio.CancelledError:
                return True, "late result", {}

        self.run_task.side_effect = run
        job_id = self.start()["id"]
        await asyncio.wait_for(entered.wait(), 2)
        self.now += broker.TTL + 1
        self.assertEqual(self.lookup(job_id)["status"], "running")
        self.assertEqual(self.start(), {"error": "busy"})
        cancelled = self.lookup(job_id, "cancel")
        self.assertEqual(cancelled, {"id": job_id, "status": "cancelled", "output": ""})
        self.assertEqual(self.start(), {"error": "busy"})
        self.assertEqual(await self.finish(job_id), cancelled)
        self.assertEqual(self.lookup(job_id, "cancel"), cancelled)

    async def test_timeout_and_exceptions_do_not_leak_contents(self):
        async def stall(_):
            await asyncio.Future()

        self.run_task.side_effect = stall
        with patch.object(broker, "TIMEOUT", 0):
            reply = await self.finish(self.start()["id"])
        self.assertEqual(reply["status"], "failed")
        self.assertIn("time limit", reply["output"])
        self.run_task.side_effect = RuntimeError("sensitive details")
        reply = await self.finish(self.start()["id"])
        self.assertEqual(reply["status"], "failed")
        self.assertNotIn("sensitive details", reply["output"] + self.log.getvalue())
        self.assertNotIn("private test task", self.log.getvalue())

    async def test_unsuccessful_assessment_and_utf8_output_limit(self):
        self.run_task.return_value = False, "verification failed", {}
        reply = await self.finish(self.start()["id"])
        self.assertEqual((reply["status"], reply["output"]), ("failed", "verification failed"))
        for n in (3000, 3001):
            self.run_task.return_value = True, "🦀" * n, {}
            reply = await self.finish(self.start()["id"])
            self.assertLessEqual(len(reply["output"].encode()), 12000)
            expected = "🦀" * 3000 if n == 3000 else "🦀" * (11970 // 4) + "\n[truncated]"
            self.assertEqual(reply["output"], expected)
        self.assertNotIn("verification failed", self.log.getvalue())

    async def test_handle_accepts_one_complete_request_per_connection(self):
        request = json.dumps(dict(op="start", owner=OWNER, task="first")).encode()
        for line in (b"not json\n", request, request + b"\n" + request + b"\n"):
            reader = asyncio.StreamReader()
            reader.feed_data(line)
            reader.feed_eof()
            writer = Mock(drain=AsyncMock())
            await self.queue.handle(reader, writer)
            writer.close.assert_called_once()
            if line.startswith(request + b"\n"):
                writer.write.assert_called_once()
                response = writer.write.call_args.args[0]
                self.assertTrue(response.endswith(b"\n"))
                await self.finish(json.loads(response)["id"])
            else:
                writer.write.assert_not_called()
        self.run_task.assert_awaited_once_with("first")


if __name__ == "__main__":
    unittest.main()
