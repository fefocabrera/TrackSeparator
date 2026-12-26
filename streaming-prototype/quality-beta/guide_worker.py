"""Local chart analysis. Input is captured mix and pre-fader vocal, never played here."""
import json
import os
from pathlib import Path
import struct
import subprocess
import sys

import numpy as np
from scipy.signal import resample_poly
from madmom_infer.audio.chroma import DeepChromaProcessor
from madmom_infer.features.chords import DeepChromaChordRecognitionProcessor
from reference_lyrics import ReferenceLyrics
from guide_metadata import MetadataLookup

RATE = 48000
resources = Path(__file__).resolve().parent


def emit(**values):
    print(json.dumps(values, ensure_ascii=False), flush=True)


def analyze(mix, voice, frame, child, chroma, decoder):
    mono = resample_poly(mix, 147, 160)
    chords = []
    for start, end, label in decoder(chroma(mono)):
        label = str(label).replace(':maj', '').replace(':min', 'm')
        chords.append([frame / RATE + start, '—' if label == 'N' else label])
    words = []
    rms = np.sqrt(np.mean(voice**2))
    if rms > max(0.001, 0.055 * np.sqrt(np.mean(mix**2))):
        # Vocal stems can be much quieter than the music. Apply a single
        # gain per window so the dynamics and transients stay intact.
        gain = min(8.0, 0.12 / rms, 0.95 / np.max(np.abs(voice)))
        samples = np.ascontiguousarray(resample_poly(voice * gain, 1, 3), dtype='<f4')
        child.stdin.write(struct.pack('<I', len(samples)) + samples.tobytes())
        child.stdin.flush()
        for line in child.stdout:
            line = line.rstrip(b'\r\n')
            if line == b'.':
                break
            stamp, separator, raw_token = line.partition(b'\t')
            if not separator or not stamp.isdigit():
                continue
            token = raw_token.decode('utf-8', errors='replace').strip()
            if token and not token.startswith(("[", "(")):
                words.append([frame / RATE + int(stamp)/100, token])
        else:
            raise RuntimeError('Whisper se cerró durante la transcripción')
    return chords, words


def main():
    # Preserve CPU time for the separation and playback pipeline.
    if hasattr(os, "nice"):
        os.nice(5)
    weights = resources / "models" / "guide"
    if weights.is_dir():
        chroma = DeepChromaProcessor(models=[str(weights / "chroma_dnn.pkl")])
        decoder = DeepChromaChordRecognitionProcessor(model=str(weights / "chords_dccrf.pkl"))
    else:
        chroma = DeepChromaProcessor()
        decoder = DeepChromaChordRecognitionProcessor()
    executable = (resources / 'whisper' / 'guide_voice.exe' if sys.platform == 'win32'
                  else resources.parent / 'MacOS' / 'guide_voice')
    child = subprocess.Popen([str(executable),
                              str(resources/'models'/'ggml-base-q5_1.bin'), sys.argv[1]],
                             stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                             creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0)
                             | getattr(subprocess, "BELOW_NORMAL_PRIORITY_CLASS", 0))
    pending = np.empty((0, 2), dtype='float32')
    start = 0
    committed = 0
    reference = None
    lookup = None
    if filename := os.environ.get("TRACKSEPARATOR_REFERENCE_LRC"):
        try:
            reference = ReferenceLyrics(Path(filename).read_text(encoding="utf-8-sig"))
        except (OSError, UnicodeError):
            pass
    if reference is None and (endpoint := os.environ.get("TRACKSEPARATOR_LYRICS_URL")):
        try:
            lookup = MetadataLookup(endpoint)
        except ValueError:
            pass
    extended = sys.argv[2:] == ["extended"]
    step = (3 if extended else 2) * RATE
    future_context = (3 if extended else 2) * RATE
    past_context = (5 if extended else 4) * RATE

    def publish(window, stop):
        nonlocal committed
        chords, words = analyze(window[:, 0], window[:, 1], start, child, chroma, decoder)
        left, right = committed / RATE, stop / RATE
        # The CRF may change its decision inside the left context. Carry its
        # current label into the new interval without rewriting earlier music.
        previous = next((label for t, label in reversed(chords) if t <= left), None)
        confirmed = [[t, label] for t, label in chords if left < t < right]
        if previous is not None:
            confirmed.insert(0, [left, previous])
        active_reference = reference or (lookup.reference if lookup else None)
        if lookup and lookup.missing_track and lookup.audd_key and lookup.audd_limit and len(window) >= 6 * RATE:
            sample = window[-8 * RATE:, 0]
            if np.max(np.abs(sample)) > .01:
                pcm = resample_poly(sample, 1, 3)
                lookup.submit_sample(np.clip(pcm * 32768, -32768, 32767).astype("<i2").tobytes())
        shown_words = (active_reference.correct(words, left, right) if active_reference else
                       [[t, word] for t, word in words if left <= t < right])
        emit(start=left, end=right, chords=confirmed, words=shown_words)
        committed = stop

    def flush():
        if start + len(pending) > committed:
            publish(pending, start + len(pending))

    try:
        while header := sys.stdin.buffer.read(12):
            frame, count = struct.unpack('<QI', header)
            if not 0 < count <= RATE*10:
                raise ValueError('Bloque de guía inválido')
            block = np.frombuffer(sys.stdin.buffer.read(count*8), dtype='<f4').reshape(count, 2)
            if np.max(np.abs(block)) <= 1e-7:
                # Finalize the last musical phrase once. Keep the models warm
                # and advance the clock without creating silent chart rows.
                flush()
                start = committed = frame + count
                pending = pending[:0]
                continue
            if frame != start + len(pending):
                flush()
                if reference:
                    reference.offset = None
                start = committed = frame
                pending = pending[:0]
            pending = np.concatenate([pending, block])
            # Publish only the center interval. Past and future audio give
            # both decoders context without revising the displayed guide.
            while start + len(pending) >= committed + step + future_context:
                stop = committed + step
                publish(pending[:stop + future_context - start], stop)
                keep = max(0, committed - past_context - start)
                pending = pending[keep:]
                start += keep
        flush()
    finally:
        if lookup:
            lookup.stop.set()
        child.stdin.close()
        child.wait()


if __name__ == '__main__':
    try:
        main()
    except Exception as exc:
        emit(error=str(exc))
        raise
