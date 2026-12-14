"""Run the shared chart worker away from the audio playback thread."""
import json
from queue import Empty, Full, Queue
import struct
import subprocess
import sys
from threading import Event, Thread

import numpy as np


class LiveGuide:
    def __init__(self, worker, language, report):
        if not worker.is_file():
            raise FileNotFoundError("Falta el motor de letra y acordes del paquete.")
        self.report = report
        self.pending = Queue(maxsize=8)
        self.cancelled = Event()
        flags = subprocess.CREATE_NO_WINDOW | subprocess.BELOW_NORMAL_PRIORITY_CLASS
        self.process = subprocess.Popen(
            [sys.executable, "-X", "utf8", "-u", str(worker), language],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, creationflags=flags)
        self.writer = Thread(target=self.write, daemon=True)
        self.reader = Thread(target=self.read, daemon=True)
        self.writer.start()
        self.reader.start()

    def submit(self, frame, mix, voice):
        if self.cancelled.is_set():
            return
        audio = np.column_stack((mix.mean(axis=1), voice)).astype("<f4", copy=False)
        try:
            self.pending.put_nowait((frame, audio))
        except Full:
            # Drop analysis when it falls behind, keeping separation and playback running.
            pass

    def write(self):
        try:
            while not self.cancelled.is_set():
                try:
                    frame, audio = self.pending.get(timeout=.2)
                except Empty:
                    continue
                self.process.stdin.write(struct.pack("<QI", frame, len(audio)))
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
            if "error" in result:
                self.report("guide_error", result["error"])
                self.cancelled.set()
                return
            self.report("guide", result)
        if not self.cancelled.is_set():
            self.report("guide_error", "El motor de letra y acordes se cerró.")
            self.cancelled.set()

    def close(self):
        self.cancelled.set()
        self.writer.join(timeout=1)
        try:
            self.process.wait(timeout=1)
        except subprocess.TimeoutExpired:
            self.process.terminate()
            self.process.wait()
        self.writer.join()
        self.reader.join()
        self.process.stdout.close()
