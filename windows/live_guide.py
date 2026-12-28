"""Run the shared chart worker away from the audio playback thread."""
import json
import os
from queue import Empty, Full, Queue
import struct
import subprocess
import sys
from threading import Event, Thread

import numpy as np


class LiveGuide:
    def __init__(self, worker, language, report, extended=False, reference=None, catalog=False):
        if not worker.is_file():
            raise FileNotFoundError("Falta el motor de letra y acordes del paquete.")
        self.report = report
        self.pending = Queue(maxsize=8)
        self.cancelled = Event()
        self.finishing = Event()
        flags = subprocess.CREATE_NO_WINDOW | subprocess.BELOW_NORMAL_PRIORITY_CLASS
        env = dict(os.environ, OPENBLAS_NUM_THREADS="1", OMP_NUM_THREADS="1", MKL_NUM_THREADS="1")
        env["TRACKSEPARATOR_CAPTURE_CLOCK"] = "1"
        if reference:
            env["TRACKSEPARATOR_REFERENCE_LRC"] = str(reference)
        if catalog:
            env.setdefault("TRACKSEPARATOR_LYRICS_URL", "https://lrclib.net/api/search")
        command = [sys.executable, "-X", "utf8", "-u", str(worker), language]
        if extended:
            command.append("extended")
        self.process = subprocess.Popen(
            command, env=env,
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, creationflags=flags)
        self.writer = Thread(target=self.write, daemon=True)
        self.reader = Thread(target=self.read, daemon=True)
        self.writer.start()
        self.reader.start()

    def submit(self, frame, mix, voice, capture_epoch=None):
        if self.cancelled.is_set():
            return
        audio = np.column_stack((mix.mean(axis=1), voice)).astype("<f4", copy=False)
        try:
            self.pending.put_nowait((frame, audio, capture_epoch))
        except Full:
            # Drop analysis when it falls behind, keeping separation and playback running.
            pass

    def write(self):
        try:
            while not self.cancelled.is_set():
                try:
                    frame, audio, capture_epoch = self.pending.get(timeout=.2)
                except Empty:
                    if self.finishing.is_set():
                        break
                    continue
                self.process.stdin.write(struct.pack("<QId", frame, len(audio), capture_epoch or 0))
                self.process.stdin.write(audio.tobytes())
                self.process.stdin.flush()
        except OSError:
            pass
        finally:
            self.process.stdin.close()

    def read(self):
        for line in self.process.stdout:
            try:
                result = json.loads(line)
            except ValueError:
                continue
            if "detected_track" in result:
                self.report("guide_track_detected", result["detected_track"])
                continue
            if "error" in result:
                self.report("guide_error", result["error"])
                self.cancelled.set()
                return
            self.report("guide", result)
        if not self.cancelled.is_set() and not self.finishing.is_set():
            self.report("guide_error", "El motor de letra y acordes se cerró.")
            self.cancelled.set()

    def close(self):
        self.finishing.set()
        try:
            self.process.wait(timeout=5)
        except subprocess.TimeoutExpired:
            self.cancelled.set()
            self.process.terminate()
            self.process.wait()
        self.writer.join()
        self.reader.join()
        self.process.stdout.close()
