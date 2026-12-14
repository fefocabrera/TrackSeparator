#!/usr/bin/env python3
"""Benchmark the realtime xumx-sliCQ ONNX path with one fused inverse transform.

This uses synthetic stereo noise to measure compute only. It does not measure
separation quality, continuous-stream boundary artifacts, or audio-device I/O.
"""
import argparse
import hashlib
import json
import statistics
import time
from pathlib import Path

import numpy as np
import onnx
import onnxruntime
import torch
from xumx_slicq_v2.separator import Separator


EXPECTED_SHA256 = "1f0cf2e927a63127ed38337b44a28cc1ce36124ceccf3f85c8b8cc9f1bd718a1"
WINDOWS = (0.512, 1.0, 1.024, 1.5, 2.0, 2.048, 3.0)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--model-dir", type=Path,
                        default=Path("/private/tmp/xumx_slicq_realtime"))
    parser.add_argument("--threads", type=int, default=3)
    parser.add_argument("--runs", type=int, default=2)
    parser.add_argument("--gains", type=float, nargs=4,
                        default=(1.0, 1.0, 1.0, 0.0),
                        metavar=("BASS", "VOCALS", "OTHER", "DRUMS"),
                        help="Linear stem gains; defaults to mute drums.")
    parser.add_argument("--verify-onnx", action="store_true",
                        help="Run ONNX's full graph checker (slow for this model).")
    args = parser.parse_args()

    model_path = args.model_dir / "xumx_slicq_v2.onnx"
    digest = hashlib.sha256(model_path.read_bytes()).hexdigest()
    if digest != EXPECTED_SHA256:
        raise SystemExit(f"Unexpected model SHA-256: {digest}")

    # The known public artifact's SHA-256 is checked above. Its full ONNX graph
    # check takes tens of seconds, so skip that redundant scan for this benchmark.
    if not args.verify_onnx:
        onnx.checker.check_model = lambda *a, **k: None

    torch.set_num_threads(args.threads)
    original_inference_session = onnxruntime.InferenceSession

    def bounded_inference_session(*session_args, **session_kwargs):
        options = session_kwargs.get("sess_options") or onnxruntime.SessionOptions()
        options.intra_op_num_threads = args.threads
        options.inter_op_num_threads = 1
        options.execution_mode = onnxruntime.ExecutionMode.ORT_SEQUENTIAL
        options.add_session_config_entry("session.intra_op.allow_spinning", "0")
        session_kwargs["sess_options"] = options
        return original_inference_session(*session_args, **session_kwargs)

    onnxruntime.InferenceSession = bounded_inference_session
    load_start = time.perf_counter()
    separator = Separator.load(
        model_path=str(args.model_dir),
        runtime_backend="onnx-cpu",
        realtime=True,
        warmup=0,
    )
    separator.quiet = True
    load_seconds = time.perf_counter() - load_start
    output_names = [f"ycomplex{i}" for i in range(70)]
    results = []

    for duration in WINDOWS:
        sample_count = round(duration * 44100)
        audio = torch.randn((1, 2, sample_count), dtype=torch.float32) * 0.02
        measurements = []
        for _ in range(args.runs):
            started = time.perf_counter()
            coefficients = separator.nsgt(audio)
            transformed = time.perf_counter()
            feeds = {
                f"xcomplex{i}": value.detach().cpu().numpy()
                for i, value in enumerate(coefficients)
            }
            estimates = separator.xumx_model.run(output_names, feeds)
            inferred = time.perf_counter()

            # Source order is bass, vocals, other, drums. Inverse NSGT is
            # linear, so combine the fader-adjusted stems here and synthesize
            # only the remix.
            fused = []
            for estimate in estimates:
                estimate = torch.as_tensor(estimate)
                fused.append(sum(gain * estimate[index]
                                 for index, gain in enumerate(args.gains)))
            output = separator.insgt(fused, sample_count)
            finished = time.perf_counter()
            measurements.append({
                "transform_s": transformed - started,
                "onnx_s": inferred - transformed,
                "single_inverse_s": finished - inferred,
                "total_s": finished - started,
            })

        median_total = statistics.median(row["total_s"] for row in measurements)
        results.append({
            "audio_seconds": duration,
            "runs": measurements,
            "median_rtf": median_total / duration,
            "output_shape": list(output.shape),
            "output_finite": bool(torch.isfinite(output).all()),
        })

    print(json.dumps({
        "model_sha256": digest,
        "threads": args.threads,
        "runs_per_window": args.runs,
        "stem_gains_bass_vocals_other_drums": args.gains,
        "model_load_seconds_excluded_from_rtf": load_seconds,
        "input": "synthetic stereo white noise at 44.1 kHz",
        "results": results,
    }, indent=2))


if __name__ == "__main__":
    main()
