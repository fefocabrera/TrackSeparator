import unittest
from contextlib import nullcontext
from queue import Full
from threading import Event
from types import SimpleNamespace
from unittest.mock import Mock, patch

import app


class StartupTests(unittest.TestCase):
    def test_full_playback_queue_waits_until_the_device_drains_it(self):
        output = Mock()
        output.put.side_effect = [Full(), Full(), None]
        self.assertTrue(app.enqueue_playback(output, [0], Event(), lambda: True))
        self.assertEqual(output.put.call_count, 3)

    def test_inactive_device_and_cancellation_stop_enqueue(self):
        output = Mock()
        stopped = Event()
        with self.assertRaisesRegex(RuntimeError, "desconectó"):
            app.enqueue_playback(output, [0], stopped, lambda: False)
        def cancel_during_wait(*_args, **_kwargs):
            stopped.set()
            raise Full
        output.put.side_effect = cancel_during_wait
        self.assertFalse(app.enqueue_playback(output, [0], stopped, lambda: True))

    def test_stalled_device_has_a_bounded_wait(self):
        output = Mock()
        output.put.side_effect = Full
        with patch.object(app, "monotonic", side_effect=[0, 0.1, 3]):
            with self.assertRaisesRegex(RuntimeError, "consumir"):
                app.enqueue_playback(output, [0], Event(), lambda: True)

    def test_capture_and_workers_start_before_waiting_for_models(self):
        for mode in app.MODES:
            with self.subTest(mode=mode["id"]):
                self.check_startup_order(mode)

    def check_startup_order(self, mode):
        events = []
        expected = ["worker"] * (2 if mode.get("gap") else 1) + ["capture"]
        session = app.Session(0, 1, 2, lambda *_: None, mode, guide_language="es")
        self.assertGreaterEqual(session.delay * (mode["window"] + mode.get("gap", 0)
                                                  if mode.get("gap") else mode["hop"]), 8)

        def launch(*args, **kwargs):
            events.append("worker")

            def readiness():
                self.assertEqual(events, expected)
                session.cancelled.set()
                return b"MODEL_READY\n" if mode["id"] == app.SIX_MODE else b"MODEL_READY\t0.1\n"

            return SimpleNamespace(stdout=SimpleNamespace(readline=readiness))

        def capture(**kwargs):
            events.append("capture")
            return nullcontext()

        with (patch.object(app.Path, "is_file", return_value=True),
              patch.object(app.Path, "is_dir", return_value=True),
              patch.object(app.subprocess, "Popen", side_effect=launch),
              patch.object(app, "LiveGuide"),
              patch.object(app.sd, "InputStream", side_effect=capture),
              patch.object(app.sd, "OutputStream", return_value=nullcontext())):
            session.process_audio()
        self.assertEqual(events, expected)


if __name__ == "__main__":
    unittest.main()
