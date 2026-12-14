#!/usr/bin/env python3
"""Measure public SCNet ONNX inference throughput on this Mac (spectrogram input)."""
import argparse
import hashlib
import json
import statistics
import time
from pathlib import Path

import numpy as np
import onnxruntime as ort

EXPECTED_SHA256 = "98228931494151762a1c4ab1ec7899a894b1f81fd4a509921a9d2f9bacc50845"
AUDIO_WINDOW_SECONDS = 11.0
DEFAULT_STREAM_STRIDE_SECONDS = 2.75


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--model", type=Path, default=Path("models/scnet.int8.onnx"))
    parser.add_argument("--threads", type=int, nargs="+", default=[1, 3, 6])
    parser.add_argument("--runs", type=int, default=3)
    parser.add_argument("--stream-stride-seconds", type=float,
                        default=DEFAULT_STREAM_STRIDE_SECONDS,
                        help="New audio emitted per overlapping-window inference")
    args = parser.parse_args()
    digest = hashlib.sha256(args.model.read_bytes()).hexdigest()
    if digest != EXPECTED_SHA256:
        raise SystemExit(f"Model checksum mismatch: {digest}")

    # Shape from the model card. Timing is inference-only; real streaming also
    # needs STFT/iSTFT, overlap-add, scheduling, and a live output queue.
    audio = np.zeros((1, 4, 2049, 476), dtype=np.float32)
    results = []
    for threads in args.threads:
        options = ort.SessionOptions()
        options.intra_op_num_threads = threads
        options.inter_op_num_threads = 1
        options.execution_mode = ort.ExecutionMode.ORT_SEQUENTIAL
        options.add_session_config_entry("session.intra_op.allow_spinning", "0")
        options.add_session_config_entry("mlas.disable_kleidiai", "1")
        session = ort.InferenceSession(str(args.model), sess_options=options,
                                       providers=["CPUExecutionProvider"])
        input_name = session.get_inputs()[0].name
        output_name = session.get_outputs()[0].name
        session.run([output_name], {input_name: audio})  # warm-up
        elapsed = []
        for _ in range(args.runs):
            start = time.perf_counter()
            output = session.run([output_name], {input_name: audio})[0]
            elapsed.append(time.perf_counter() - start)
        median = statistics.median(elapsed)
        results.append({
            "threads": threads,
            "seconds_per_window": elapsed,
            "median_seconds_per_window": median,
            "window_audio_seconds": AUDIO_WINDOW_SECONDS,
            "window_rtf": median / AUDIO_WINDOW_SECONDS,
            "stream_stride_seconds": args.stream_stride_seconds,
            "overlapping_stream_rtf": median / args.stream_stride_seconds,
            "output_shape": list(output.shape),
            "output_finite": bool(np.isfinite(output).all()),
        })
        del session, output
    print(json.dumps({
        "model": str(args.model),
        "sha256": digest,
        "onnxruntime": ort.__version__,
        "providers": ["CPUExecutionProvider"],
        "results": results,
    }, indent=2))


if __name__ == "__main__":
    main()
