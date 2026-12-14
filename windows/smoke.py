"""Verify that the shared worker can load its model and separate PCM."""
import subprocess
import sys
import struct

import numpy as np

from app import MODELS, RATE, WINDOW, WORKER


def main():
    time = np.arange(WINDOW, dtype=np.float64) / RATE
    tone = (0.1 * np.sin(2 * np.pi * 220 * time)).astype("<f4")
    audio = np.column_stack((tone, tone))
    payload = struct.pack("<I4f", WINDOW, 1, 0, 1, 1) + audio.tobytes()
    result = subprocess.run(
        [sys.executable, "-u", str(WORKER), "--model-dir", str(MODELS),
         "--seconds", "2", "--threads", "2", "--stream"],
        input=payload, capture_output=True, timeout=180,
    )
    if result.returncode:
        raise RuntimeError(result.stderr.decode(errors="replace"))
    _, marker, output = result.stdout.partition(b"MODEL_READY\t")
    assert marker, "El separador no confirmó que estuviera listo"
    _, pcm = output.split(b"\n", 1)
    assert len(pcm) == audio.nbytes
    samples = np.frombuffer(pcm, dtype="<f4")
    assert np.isfinite(samples).all() and np.any(samples)
    assert not np.allclose(samples, audio.ravel())
    print(f"Separación válida: {samples.size // 2} cuadros en estéreo.")


if __name__ == "__main__":
    main()
