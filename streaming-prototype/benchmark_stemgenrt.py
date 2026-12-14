#!/usr/bin/env python3
"""Benchmark StemgenRT causal 128-sample hops on synthetic stereo audio."""

import argparse
import json
import resource
import statistics
import sys
import time
from pathlib import Path

import numpy as np
import onnxruntime as ort
from stemgenrt.streaming import HOP_SAMPLES, MODEL_SHA256, SAMPLE_RATE, StreamingSeparator


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--model", type=Path, default=Path("stemgenrt/models/independent.onnx"))
    parser.add_argument("--sha256", help="Expected SHA-256; required for experimental model files")
    parser.add_argument("--threads", type=int, default=1, help="ONNX Runtime intra-op threads")
    parser.add_argument("--provider", choices=("cpu", "coreml"), default="cpu")
    parser.add_argument("--warmup-hops", type=int, default=500)
    parser.add_argument("--measure-hops", type=int, default=10000)
    args = parser.parse_args()
    if args.warmup_hops < 1 or args.measure_hops < 1:
        parser.error("warmup and measure hops must both be positive")

    providers = ["CPUExecutionProvider"]
    if args.provider == "coreml":
        providers = [
            ("CoreMLExecutionProvider", {
                "MLComputeUnits": "CPUAndGPU",
                "RequireStaticInputShapes": "1",
            }),
            "CPUExecutionProvider",
        ]
    separator = StreamingSeparator(args.model, expected_sha256=args.sha256 or MODEL_SHA256,
                                   intra_op_threads=args.threads, providers=providers)
    rng = np.random.default_rng(39172)
    phase = 0

    def next_hop() -> np.ndarray:
        nonlocal phase
        t = (phase + np.arange(HOP_SAMPLES, dtype=np.float32)) / SAMPLE_RATE
        left = 0.2 * np.sin(2 * np.pi * 110 * t) + 0.1 * np.sin(2 * np.pi * 880 * t)
        right = 0.2 * np.sin(2 * np.pi * 110 * t + 0.07) + 0.1 * np.sin(2 * np.pi * 660 * t)
        noise = rng.normal(0, 0.015, (2, HOP_SAMPLES)).astype(np.float32)
        phase += HOP_SAMPLES
        return np.ascontiguousarray(np.stack((left, right)) + noise)

    for _ in range(args.warmup_hops):
        separator.process_chunk(next_hop())

    times = np.empty(args.measure_hops, dtype=np.float64)
    started = time.perf_counter()
    for index in range(args.measure_hops):
        hop = next_hop()
        before = time.perf_counter()
        separator.process_chunk(hop)
        times[index] = time.perf_counter() - before
    elapsed = time.perf_counter() - started
    audio_seconds = args.measure_hops * HOP_SAMPLES / SAMPLE_RATE
    rss_mb = resource.getrusage(resource.RUSAGE_SELF).ru_maxrss / (1024 * 1024)

    result = {
        "model": str(args.model),
        "model_sha256": args.sha256 or "release default",
        "runtime": f"onnxruntime {ort.__version__}",
        "intra_op_threads": args.threads,
        "providers": args.provider,
        "python": sys.version.split()[0],
        "cpu": "Intel Core i7, 6 cores",
        "hop_samples": HOP_SAMPLES,
        "hop_audio_ms": HOP_SAMPLES / SAMPLE_RATE * 1000,
        "warmup_hops": args.warmup_hops,
        "measured_hops": args.measure_hops,
        "audio_processed_seconds": audio_seconds,
        "wall_seconds": elapsed,
        "rtf": elapsed / audio_seconds,
        "inference_rtf": float(times.sum() / audio_seconds),
        "mean_ms_per_hop": float(times.mean() * 1000),
        "median_ms_per_hop": float(statistics.median(times) * 1000),
        "p95_ms_per_hop": float(np.percentile(times, 95) * 1000),
        "p99_ms_per_hop": float(np.percentile(times, 99) * 1000),
        "max_ms_per_hop": float(times.max() * 1000),
        "max_rss_mb": rss_mb,
        "meets_hop_deadline_mean": float(times.mean()) < HOP_SAMPLES / SAMPLE_RATE,
        "meets_hop_deadline_p99": float(np.percentile(times, 99)) < HOP_SAMPLES / SAMPLE_RATE,
    }
    print(json.dumps(result, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
