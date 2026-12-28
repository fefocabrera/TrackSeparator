"""Verify mode dispatch and streaming framing with synthetic capture callbacks.

A fake device and fake native worker permit deterministic checks without
possibly changing system audio routes or needing a Windows audio endpoint.
"""
from contextlib import contextmanager
from io import BytesIO
from pathlib import Path
import struct
import sys
from tempfile import TemporaryDirectory
from types import SimpleNamespace
import unittest
from unittest.mock import MagicMock, patch

import numpy as np

# The unit test exercises callbacks against an injected sounddevice facade,
# not the OS audio backend. This also lets it run on Linux without PortAudio.
if "sounddevice" not in sys.modules:
    sys.modules["sounddevice"] = SimpleNamespace()

import app

SIX = {"id": app.SIX_MODE, "title": "HTDemucs · 6 pistas (experimental)",
       "window": 7.5, "hop": 7.5, "refine": False}
FLUID = {"id": "fluid", "window": 2, "hop": 1, "refine": False}


class SixModeCheck(unittest.TestCase):
    def run_session(self, mode, with_guide=False):
        frames = int(mode["window"] * app.RATE)
        six = mode["id"] == app.SIX_MODE
        pcm = np.zeros((frames, 2), dtype="<f4").tobytes()
        voice = np.full(frames, .1, dtype="<f4").tobytes() if with_guide else b""
        worker = SimpleNamespace(stdout=BytesIO((b"MODEL_READY\n" if six else
                                                 b"MODEL_READY\t.1\n") + pcm + voice),
                                 stdin=BytesIO())
        statuses = []
        session = None

        def report(key, value):
            statuses.append((key, value))
            if key == "status" and value.startswith("Filtro activo."):
                session.cancelled.set()

        session = app.Session(1, 2, 0, report, mode, "es" if with_guide else None)
        session.gains = tuple(index / session.stem_count for index in range(session.stem_count))
        guide = MagicMock()
        guide.cancelled.is_set.return_value = False

        @contextmanager
        def input_stream(callback, **_):
            block = np.zeros((app.RATE // 10, 2), dtype=np.float32)
            for _ in range(frames // len(block)):
                callback(block, len(block), None, SimpleNamespace(input_overflow=False))
            yield SimpleNamespace(active=True)

        @contextmanager
        def output_stream(**_):
            yield SimpleNamespace(active=True)

        facade = SimpleNamespace(InputStream=input_stream, OutputStream=output_stream,
                                 WasapiSettings=lambda **_: None)
        with TemporaryDirectory() as temporary:
            model_dir = Path(temporary)
            runtime = model_dir / "htdemucs"
            runtime.mkdir()
            if six:
                for name in ("htdemucs_sample_worker.exe", "stems.dll"):
                    (runtime / name).touch()
                (model_dir / app.SIX_MODEL).touch()
            else:
                # The default mode must not depend on new HTDemucs weights or DLLs.
                (model_dir / "xumx_slicq_v2.onnx").touch()
            with patch.multiple(app, MODELS=model_dir, HT_RUNTIME=runtime, sd=facade), \
                    patch.object(app.subprocess, "Popen", return_value=worker) as launch, \
                    patch.object(app, "LiveGuide", return_value=guide):
                session.process_audio()

            command = launch.call_args.args[0]
            self.assertEqual(launch.call_count, 1)
            if six:
                self.assertEqual(command[-1], "--six")
                self.assertEqual(command[1], str(model_dir / app.SIX_MODEL))
                self.assertEqual(command[3], str(frames))
            else:
                self.assertEqual(command[0], sys.executable)
                self.assertIn("--stream", command)

            fmt = f"<I{session.stem_count}f"
            size = struct.calcsize(fmt)
            payload = worker.stdin.getvalue()
            header = struct.unpack(fmt, payload[:size])
            self.assertEqual(header[0], frames | ((1 << 31) if with_guide else 0))
            np.testing.assert_allclose(header[1:], session.gains, rtol=1e-6)
            self.assertEqual(payload[size:], pcm)
            self.assertTrue(session.cancelled.is_set())
            if with_guide:
                guide.submit.assert_called_once()
                guide_frame, mix, vocals = guide.submit.call_args.args
                self.assertEqual(guide_frame, 0)
                self.assertEqual(len(mix), frames)
                np.testing.assert_allclose(vocals, .1)
            else:
                guide.submit.assert_not_called()

    def test_default_session_does_not_start_six_worker(self):
        self.run_session(FLUID)

    def test_six_session_has_six_gains_and_no_xumx_dependency(self):
        self.run_session(SIX)

    def test_six_session_always_requests_unfiltered_guide_vocals(self):
        self.run_session(SIX, with_guide=True)

    def test_faders_hidden_in_default_mode(self):
        fake = SimpleNamespace(mode=MagicMock(), six_widgets=[MagicMock() for _ in range(6)],
                               blend_label=MagicMock(), blend_control=MagicMock(),
                               blend_readout=MagicMock())
        fake.mode.current.return_value = 0
        with patch.object(app, "MODES", [FLUID, SIX]):
            app.App.update_mode(fake)
            for widget in fake.six_widgets:
                widget.grid_remove.assert_called_once()
            fake.mode.current.return_value = 1
            app.App.update_mode(fake)
            for widget in fake.six_widgets:
                widget.grid.assert_called_once()

    def test_four_mode_only_reads_initial_four_faders(self):
        session = app.Session(1, 2, 0, lambda *_: None, FLUID)
        fake = SimpleNamespace(session=session, gains=[MagicMock() for _ in range(6)], blend=MagicMock())
        for number, gain in enumerate(fake.gains):
            gain.get.return_value = number
        app.App.update_gains(fake)
        self.assertEqual(session.gains, (0, 1, 2, 3))
        for slider in fake.gains[4:]:
            slider.get.assert_not_called()


if __name__ == "__main__":
    unittest.main()
