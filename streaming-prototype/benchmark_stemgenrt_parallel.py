#!/usr/bin/env python3
"""Benchmark StemgenRT's three ONNX branches on independent CPU workers."""

import argparse
from concurrent.futures import ThreadPoolExecutor
import json
import resource
import statistics
import sys
import time
from pathlib import Path

import numpy as np
import onnxruntime as ort
from stemgenrt.streaming import HOP_SAMPLES, SAMPLE_RATE


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--partitions", type=Path, default=Path("stemgenrt/models/partitions"))
    parser.add_argument("--warmup-hops", type=int, default=500)
    parser.add_argument("--measure-hops", type=int, default=10000)
    args = parser.parse_args()
    if args.warmup_hops < 1 or args.measure_hops < 1:
        parser.error("warmup and measure hops must both be positive")

    names = ("drums", "bass", "vocals")
    sessions = {}
    states = {}
    outputs = {}
    for name in names:
        options = ort.SessionOptions()
        options.intra_op_num_threads = 1
        options.inter_op_num_threads = 1
        options.execution_mode = ort.ExecutionMode.ORT_SEQUENTIAL
        options.add_session_config_entry("session.intra_op.allow_spinning", "0")
        options.add_session_config_entry("session.inter_op.allow_spinning", "0")
        options.add_session_config_entry("mlas.disable_kleidiai", "1")
        session = ort.InferenceSession(
            str(args.partitions / f"{name}.onnx"),
            sess_options=options,
            providers=["CPUExecutionProvider"],
        )
        nodes = session.get_inputs()
        branch_states = {
            node.name: np.zeros(tuple(node.shape), dtype=np.float32)
            for node in nodes if node.name != "audio_chunk"
        }
        sessions[name] = session
        states[name] = branch_states
        outputs[name] = [node.name for node in session.get_outputs()]

    rng = np.random.default_rng(39172)
    phase = 0

    def next_hop() -> np.ndarray:
        nonlocal phase
        t = (phase + np.arange(HOP_SAMPLES, dtype=np.float32)) / SAMPLE_RATE
        left = 0.2 * np.sin(2 * np.pi * 110 * t) + 0.1 * np.sin(2 * np.pi * 880 * t)
        right = 0.2 * np.sin(2 * np.pi * 110 * t + 0.07) + 0.1 * np.sin(2 * np.pi * 660 * t)
        noise = rng.normal(0, 0.015, (2, HOP_SAMPLES)).astype(np.float32)
        phase += HOP_SAMPLES
        return np.ascontiguousarray(np.stack((left, right)) + noise)[None]

    def infer(name: str, audio: np.ndarray):
        session = sessions[name]
        values = session.run(outputs[name], {"audio_chunk": audio, **states[name]})
        states[name] = dict(zip(states[name], values[1:]))
        return values[0]

    latencies = np.empty(args.measure_hops, dtype=np.float64)
    with ThreadPoolExecutor(max_workers=3, thread_name_prefix="stemgenrt") as workers:
        for _ in range(args.warmup_hops):
            audio = next_hop()
            tuple(f.result() for f in (workers.submit(infer, name, audio) for name in names))

        started = time.perf_counter()
        for index in range(args.measure_hops):
            audio = next_hop()
            before = time.perf_counter()
            tuple(f.result() for f in (workers.submit(infer, name, audio) for name in names))
            latencies[index] = time.perf_counter() - before
        elapsed = time.perf_counter() - started

    audio_seconds = args.measure_hops * HOP_SAMPLES / SAMPLE_RATE
    p95 = float(np.percentile(latencies, 95))
    p99 = float(np.percentile(latencies, 99))
    hop_seconds = HOP_SAMPLES / SAMPLE_RATE
    result = {
        "model": str(args.partitions),
        "runtime": f"onnxruntime {ort.__version__}",
        "python": sys.version.split()[0],
        "cpu": "Intel Core i7, 6 cores",
        "workers": 3,
        "threads_per_worker": 1,
        "hop_samples": HOP_SAMPLES,
        "hop_audio_ms": hop_seconds * 1000,
        "warmup_hops": args.warmup_hops,
        "measured_hops": args.measure_hops,
        "audio_processed_seconds": audio_seconds,
        "wall_seconds": elapsed,
        "rtf": elapsed / audio_seconds,
        "inference_rtf": float(latencies.sum() / audio_seconds),
        "mean_ms_per_hop": float(latencies.mean() * 1000),
        "median_ms_per_hop": float(statistics.median(latencies) * 1000),
        "p95_ms_per_hop": p95 * 1000,
        "p99_ms_per_hop": p99 * 1000,
        "max_ms_per_hop": float(latencies.max() * 1000),
        "max_rss_mb": resource.getrusage(resource.RUSAGE_SELF).ru_maxrss / (1024 * 1024),
        "meets_hop_deadline_mean": float(latencies.mean()) < hop_seconds,
        "meets_hop_deadline_p99": p99 < hop_seconds,
    }
    print(json.dumps(result, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
