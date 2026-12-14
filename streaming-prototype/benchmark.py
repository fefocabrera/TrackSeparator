#!/usr/bin/env python3
"""Measure Demucs window inference cost for a simple streaming schedule.

This is a compute benchmark, not a production streaming separator. It creates
synthetic audio in memory and intentionally does not capture or save user audio.
"""

import argparse
import json
import platform
import resource
import statistics
import sys
import time


def parse_args():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--model", default="htdemucs_6s", help="htdemucs_6s exposes guitar/piano stems")
    parser.add_argument("--device", choices=("cpu",), default="cpu")
    parser.add_argument("--window", type=float, default=8.0, help="input context, seconds")
    parser.add_argument("--hop", type=float, default=4.0, help="new audio emitted per inference, seconds")
    parser.add_argument("--iterations", type=int, default=4)
    parser.add_argument("--threads", type=int, default=6)
    args = parser.parse_args()
    if args.window <= 0 or args.hop <= 0:
        parser.error("--window and --hop must be positive")
    if args.hop > args.window:
        parser.error("--hop cannot exceed --window for overlapping windows")
    if args.iterations < 1 or args.threads < 1:
        parser.error("--iterations and --threads must be at least 1")
    if args.window < 7.8:
        parser.error("HTDemucs requires an approximately 7.8 second context window")
    return args


def main():
    args = parse_args()
    import numpy as np
    import torch
    from demucs.apply import apply_model
    from demucs.pretrained import get_model

    torch.set_num_threads(args.threads)
    torch.manual_seed(7)
    np.random.seed(7)
    started = time.perf_counter()
    model = get_model(args.model)
    model.to(args.device).eval()
    model_load_s = time.perf_counter() - started
    sr = model.samplerate
    samples = round(args.window * sr)
    # Continuous synthetic stereo input; consecutive views overlap by window-hop.
    stream_samples = samples + round(args.hop * sr * (args.iterations + 1))
    stream = torch.randn(1, 2, stream_samples, dtype=torch.float32) * 0.05

    results = []
    for index in range(args.iterations + 1):
        offset = round(index * args.hop * sr)
        window = stream[..., offset : offset + samples]
        start = time.perf_counter()
        with torch.inference_mode():
            apply_model(
                model,
                window,
                device=args.device,
                shifts=0,
                split=True,
                overlap=0.25,
                progress=False,
            )
        elapsed = time.perf_counter() - start
        if index == 0:
            warmup_s = elapsed
            continue
        rtf = elapsed / args.hop
        results.append({"iteration": index, "inference_seconds": elapsed, "rtf": rtf})

    rtfs = [item["rtf"] for item in results]
    report = {
        "model": args.model,
        "device": args.device,
        "machine": platform.machine(),
        "platform": platform.platform(),
        "python": sys.version.split()[0],
        "torch": torch.__version__,
        "sample_rate": sr,
        "window_seconds": args.window,
        "hop_seconds": args.hop,
        "threads": args.threads,
        "model_load_seconds": model_load_s,
        "first_inference_warmup_seconds": warmup_s,
        "iterations": results,
        "median_rtf": statistics.median(rtfs),
        "best_rtf": min(rtfs),
        # macOS reports ru_maxrss in bytes; Linux reports KiB.
        "max_rss_mb": resource.getrusage(resource.RUSAGE_SELF).ru_maxrss
        / (1024 * 1024 if sys.platform == "darwin" else 1024),
        "compute_candidate_for_realtime": statistics.median(rtfs) < 1.0,
        "limitations": [
            "synthetic signal; separation quality was not evaluated",
            "full-window inference per hop; no stateful readout, crossfade, or incremental model execution",
            "does not include audio capture, output routing, or playback buffering",
        ],
    }
    print(json.dumps(report, indent=2))


if __name__ == "__main__":
    main()
