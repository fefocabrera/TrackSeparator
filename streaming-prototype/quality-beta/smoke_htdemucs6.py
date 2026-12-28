#!/usr/bin/env python3
"""Test the experimental 6-stem worker with generated, non-musical PCM.

Usage: python3 smoke_htdemucs6.py WORKER LIBSTEMS MODEL [--frames 360000]
Tests the actual worker/weights; no audio file, network, or OS capture.
"""
import argparse
from array import array
import math
import struct
import subprocess
import sys
import time


def packed_floats(values):
    result = array("f", values)
    if sys.byteorder != "little":
        result.byteswap()
    return result.tobytes()


def floats(data):
    result = array("f")
    result.frombytes(data)
    if sys.byteorder != "little":
        result.byteswap()
    return result


def request(frames, pcm, gains, voice=False):
    return struct.pack("<I6f", frames | (0x80000000 if voice else 0), *gains) + pcm


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("worker")
    parser.add_argument("library")
    parser.add_argument("model")
    parser.add_argument("--frames", default=360000, type=int)
    parser.add_argument("--timeout", default=180, type=int)
    args = parser.parse_args()
    frames = args.frames
    if not 0 < frames <= 480000:
        parser.error("frame count outside valid worker range")
    pcm = packed_floats(sample for frame in range(frames) for sample in (
        0.07 * math.sin(2 * math.pi * 220 * frame / 48000),
        0.06 * math.sin(2 * math.pi * 330 * frame / 48000),
    ))
    zero = b"\0" * len(pcm)
    unity = (1,) * 6
    cases = [(pcm, unity, False), (pcm, (0,) * 6, False),
             (zero, unity, True), (pcm, (1, 1, 1, 1, 0, 1), True),
             (pcm, (1, 1, 1, 1, 1, 0), True)]
    start = time.monotonic()
    result = subprocess.run(
        [args.worker, args.model, args.library, str(frames), "--six"],
        input=b"".join(request(frames, *case) for case in cases),
        capture_output=True, check=True, timeout=args.timeout,
    )
    assert result.stdout.startswith(b"MODEL_READY\n"), "No model readiness"
    output = result.stdout[len(b"MODEL_READY\n"):]
    mix_size = frames * 8
    voice_size = frames * 4
    decoded = []
    for _, _, with_voice in cases:
        mix, output = output[:mix_size], output[mix_size:]
        assert len(mix) == mix_size
        mix_pcm = floats(mix)
        assert all(map(math.isfinite, mix_pcm))
        guide = None
        if with_voice:
            voice, output = output[:voice_size], output[voice_size:]
            assert len(voice) == voice_size
            guide = floats(voice)
            assert all(map(math.isfinite, guide))
        decoded.append((mix, mix_pcm, guide))
    assert not output, "Unexpected trailing worker output"
    assert decoded[0][0] == pcm, "Unity gains changed the mix"
    assert not any(decoded[1][1]), "All-zero faders did not mute"
    assert not any(decoded[2][1]) and not any(decoded[2][2]), "Silence was not silent"
    assert decoded[3][0] != pcm and decoded[4][0] != pcm, "Gain did not change the mix"
    assert decoded[3][0] != decoded[4][0], "Guitar and piano controls produced identical PCM"
    assert max(abs(a-b) for a, b in zip(decoded[3][2], decoded[4][2])) <= 1e-5, "Guide depends on faders"
    print(f"HTDemucs six-stem worker: unity, mute, silence, guitar/piano and guide protocol OK ({time.monotonic() - start:.2f}s total, two full inferences).")


if __name__ == "__main__":
    main()
