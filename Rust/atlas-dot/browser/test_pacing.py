import asyncio
import json
from types import SimpleNamespace
import unittest
from unittest.mock import patch

import broker
import fastjpeg


class Pacing(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        self.capture = broker.Capture("fixture", None, None)

    def samples(self, *seconds):
        with patch.object(broker, "time", SimpleNamespace(monotonic=lambda: 1.0)):
            for delay in seconds:
                self.capture.pending.append((1 - delay, 12000))
                self.capture.decoded()

    def test_fast_link_recovers_after_jitter_without_more_credits(self):
        self.samples(*([0.010] * 8))
        self.assertEqual(self.capture.period(), 1 / 60)
        self.samples(0.095, 0.014, 0.130)
        self.assertTrue(self.capture.congested())
        self.assertEqual(self.capture.window(), 2)
        self.assertGreaterEqual(self.capture.period(), 1 / 30)
        self.samples(*([0.010] * 18))
        self.assertFalse(self.capture.congested())
        self.assertEqual(self.capture.period(), 1 / 60)

    def test_only_stable_links_can_expand_window_for_sixty_hz(self):
        self.samples(*([0.056] * 3))
        self.assertEqual(self.capture.window(), 2)
        self.samples(0.056)
        self.assertEqual(self.capture.window(), 4)
        self.assertEqual(self.capture.period(), 1 / 60)
        self.capture.pending.append((0.99, 320 * 1024))
        self.assertEqual(self.capture.window(), 2)
        self.assertGreaterEqual(self.capture.period(), 1 / 30)

    def test_typing_does_not_starve_changed_frames(self):
        for command in ("key", "text", "scroll"):
            self.capture.changed(command)
        self.assertEqual(self.capture.revision, 0)
        self.capture.changed("pointer", "down")
        self.assertEqual(self.capture.revision, 1)

    def test_encoder_budget_has_headroom_and_recovers(self):
        self.capture.measured(0.024)
        self.assertAlmostEqual(self.capture.period(), 0.024 / 0.9)
        for _ in range(10):
            self.capture.measured(0.005)
        self.assertEqual(self.capture.period(), 1 / 60)
        self.assertLess(fastjpeg.settings(True, True)[0], fastjpeg.settings(True)[0])
        self.assertEqual(fastjpeg.settings(False, True), fastjpeg.settings(False))


class Freshness(unittest.IsolatedAsyncioTestCase):
    async def test_input_during_encode_rechecks_pixels_and_cannot_starve(self):
        for newest in [{}, {"jpeg": "fresh"}]:
            with self.subTest(newest=newest):
                frames, sent = [], []

                def sample(**options):
                    frames.append(options)
                    return {"jpeg": "in-flight"} if len(frames) == 1 else newest

                async def encode(function, **options):
                    frame = function(**options)
                    capture.changed("navigate")
                    return frame

                def write(data):
                    sent.append(json.loads(data)["jpeg"])
                    capture.stopping = True

                tab = broker.Tab(SimpleNamespace(frame=sample, closed=False))
                writer = SimpleNamespace(write=write, drain=lambda: asyncio.sleep(0))
                capture = broker.Capture("fixture", tab, writer)
                capture.last = {"jpeg": "old"}
                capture.decoded()
                capture.changed("scroll")
                capture.measured(0.025)
                with patch.object(broker.asyncio, "to_thread", side_effect=encode):
                    await asyncio.wait_for(capture.run(), 1)
                self.assertEqual(sent, [newest.get("jpeg", "in-flight")])
                self.assertEqual(len(frames), 2)
                self.assertTrue(frames[0]["compact"])
                self.assertEqual(len(capture.pending), 1)
