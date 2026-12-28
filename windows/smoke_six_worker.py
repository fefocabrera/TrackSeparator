"""Smoke-test the native worker using generated stereo test tones only.

No audio files, streams, or user data are needed. This verifies the worker's
framing, model loading and numeric invariants, not musical separation quality.
"""
import argparse
from array import array
import math
from pathlib import Path
import struct
import subprocess
import sys

from prepare_six_model import MODEL_SHA256, SIX_MODEL, matches

RATE = 48000


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--worker", required=True, type=Path)
    parser.add_argument("--library", required=True, type=Path)
    parser.add_argument("--models", required=True, type=Path)
    parser.add_argument("--frames", type=int, default=360000)
    parser.add_argument("--check-legacy", action="store_true",
                        help="Also smoke-test the existing four-source native protocol")
    args = parser.parse_args()
    if not 1 <= args.frames <= RATE * 10:
        parser.error("invalid frame count")
    if sys.byteorder != "little":
        parser.error("requires little-endian host")
    assert matches(args.models / SIX_MODEL, MODEL_SHA256), "model digest mismatch"
    frames = args.frames
    tone = array("f")
    for index in range(frames):
        time = index / RATE
        tone.extend((.03 * math.sin(2 * math.pi * 223 * time),
                     .02 * math.sin(2 * math.pi * 337 * time)))
    pcm = tone.tobytes()
    packets = (
        struct.pack("<I6f", frames, *([1.] * 6)) + pcm,
        struct.pack("<I6f", frames | (1 << 31), 1., 1., 1., 1., 0., 1.) + pcm,
        struct.pack("<I6f", frames, 1., 1., 1., 1., 1., 0.) + pcm,
        struct.pack("<I6f", frames, *([0.] * 6)) + pcm,
    )
    command = [str(args.worker), str(args.models / SIX_MODEL), str(args.library), str(frames), "--six"]
    process = subprocess.run(command, input=b"".join(packets), capture_output=True, timeout=600)
    if process.returncode:
        raise RuntimeError(process.stderr.decode(errors="replace"))
    marker = b"MODEL_READY\n"
    assert process.stdout.startswith(marker), "missing worker readiness marker"
    result = process.stdout[len(marker):]
    assert len(result) == 4 * len(pcm) + frames * 4, "incorrect response size"
    assert result[:len(pcm)] == pcm, "unity mix should preserve the original input exactly"
    voice_and_mixed = result[len(pcm): -len(pcm)]
    samples = array("f")
    samples.frombytes(voice_and_mixed)
    assert all(math.isfinite(value) for value in samples), "non-finite mix/guide output"
    guitar_muted = result[len(pcm):2*len(pcm)]
    piano_muted = result[-2*len(pcm):-len(pcm)]
    assert guitar_muted != piano_muted, "guitar and piano controls returned the same result"
    silent = array("f")
    silent.frombytes(result[-len(pcm):])
    assert not any(silent), "all gains zero must be silent"
    print("HTDemucs 6s native smoke passed: unity, distinct guitar/piano controls, guide packet, all-muted.")

    if args.check_legacy:
        # Same native executable, but without the additional mode switch or
        # frame-count field. This catches a wire-protocol regression in Hybrid.
        legacy = args.models / "htdemucs-42M-v1.0-F16.gguf"
        assert matches(legacy, "0531c009533f69d292f71263815d447ce23224062fbf6335db19d3577efb87c7")
        os_mode = [str(args.worker), str(legacy), str(args.library), str(frames)]
        run = subprocess.run(os_mode, input=struct.pack("<4f", 1., 1., 1., 1.) + pcm,
                             capture_output=True, timeout=600)
        assert run.returncode == 0, run.stderr.decode(errors="replace")
        assert run.stdout == marker + pcm, "legacy four-track unity/framing regression"
        print("Legacy native four-stem smoke passed.")


if __name__ == "__main__":
    main()
