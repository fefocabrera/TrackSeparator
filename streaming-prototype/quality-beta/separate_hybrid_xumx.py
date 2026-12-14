#!/usr/bin/env python3
"""Separate one in-memory stereo PCM window captured from Spotify with XUMX-SliCQ.

PCM is read only from stdin. The script never opens an audio file and emits
metrics only; separated samples stay in memory and are discarded on exit.
"""

import argparse
import hashlib
import json
import sys
import time
from pathlib import Path

if sys.platform != "win32":
    import resource

MODEL_SHA256 = "1f0cf2e927a63127ed38337b44a28cc1ce36124ceccf3f85c8b8cc9f1bd718a1"
CAPTURE_RATE = 48_000
MODEL_RATE = 44_100


def rms(value):
    import numpy as np

    array = np.asarray(value, dtype=np.float64)
    return float(np.sqrt(np.mean(np.square(array)))) if array.size else 0.0


def enforce_mixture_consistency(coefficients, estimates):
    """Rescale source masks so their complex sum reconstructs the input."""
    import numpy as np
    import torch

    consistent = []
    for mixture_block, estimate_block in zip(coefficients, estimates):
        estimate_array = np.asarray(estimate_block)
        magnitudes = np.hypot(estimate_array[..., 0], estimate_array[..., 1])
        denominator = np.maximum(magnitudes.sum(axis=0, keepdims=True), 1e-8)
        normalized_masks = magnitudes / denominator
        mixture_array = mixture_block.detach().cpu().numpy()
        adjusted = np.ascontiguousarray(
            normalized_masks[..., None] * mixture_array[None, ...], dtype=np.float32
        )
        consistent.append(torch.from_numpy(adjusted))
    return consistent


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--model-dir", type=Path, default=Path("/private/tmp/xumx_slicq_realtime"))
    parser.add_argument("--seconds", type=float, required=True)
    parser.add_argument("--threads", type=int, default=2)
    parser.add_argument("--gains", type=float, nargs=4, default=(1.0, 1.0, 1.0, 1.0),
                        metavar=("BASS", "VOCALS", "OTHER", "DRUMS"))
    parser.add_argument("--emit-pcm", action="store_true",
                        help="append the processed PCM in memory after the JSON report")
    parser.add_argument("--emit-compare", action="store_true",
                        help="render and append full, no-drums, no-bass and no-vocals previews")
    parser.add_argument("--stream", action="store_true",
                        help="stay loaded and process fixed windows until stdin closes")
    parser.add_argument("--refine", action="store_true")
    args = parser.parse_args()
    if not 0.5 <= args.seconds <= 9.0:
        parser.error("--seconds must be between 0.5 and 9.0")
    if args.threads < 1 or args.threads > 6:
        parser.error("--threads must be between 1 and 6")
    if sum((args.emit_pcm, args.emit_compare, args.stream)) > 1:
        parser.error("--emit-pcm, --emit-compare and --stream are exclusive")

    import numpy as np
    model_path = args.model_dir / "xumx_slicq_v2.onnx"
    digest = hashlib.sha256(model_path.read_bytes()).hexdigest()
    if digest != MODEL_SHA256:
        raise SystemExit(f"Unexpected xumx-SliCQ model SHA-256: {digest}")

    import onnx
    import onnxruntime
    import torch
    from scipy.signal import resample_poly
    from xumx_slicq_v2.separator import Separator

    # The model file is pinned by SHA-256; avoid a redundant graph scan which
    # takes tens of seconds on this machine.
    onnx.checker.check_model = lambda *unused_args, **unused_kwargs: None
    torch.set_num_threads(args.threads)
    torch.set_num_interop_threads(1)
    original_session = onnxruntime.InferenceSession

    def bounded_session(*session_args, **session_kwargs):
        options = session_kwargs.get("sess_options") or onnxruntime.SessionOptions()
        options.intra_op_num_threads = args.threads
        options.inter_op_num_threads = 1
        options.execution_mode = onnxruntime.ExecutionMode.ORT_SEQUENTIAL
        options.add_session_config_entry("session.intra_op.allow_spinning", "0")
        session_kwargs["sess_options"] = options
        return original_session(*session_args, **session_kwargs)

    onnxruntime.InferenceSession = bounded_session
    load_start = time.perf_counter()
    separator = Separator.load(
        model_path=str(args.model_dir), runtime_backend="onnx-cpu", realtime=True, warmup=0
    )
    refiner = None
    if args.refine:
        from refine import Refiner
        refiner = Refiner(args.model_dir / "refined")
    separator.quiet = True
    model_load_s = time.perf_counter() - load_start
    print(f"MODEL_READY\t{model_load_s:.4f}", flush=True)

    expected_bytes = round(args.seconds * CAPTURE_RATE) * 2 * np.dtype("<f4").itemsize
    if args.stream:
        gain_bytes = 4 * np.dtype("<f4").itemsize

        def read_exact(stream, size):
            chunks = bytearray()
            while len(chunks) < size:
                chunk = stream.read(size - len(chunks))
                if not chunk:
                    return bytes(chunks)
                chunks.extend(chunk)
            return bytes(chunks)

        names = [f"ycomplex{index}" for index in range(70)]
        while True:
            packed_frames = read_exact(sys.stdin.buffer, 4)
            if not packed_frames:
                break
            if len(packed_frames) != 4:
                raise SystemExit("Incomplete frame-count header on streaming input")
            playback_frames = int.from_bytes(packed_frames, byteorder="little")
            include_voice = bool(playback_frames & (1 << 31))
            playback_frames &= (1 << 31) - 1
            if not CAPTURE_RATE // 2 <= playback_frames <= CAPTURE_RATE * 9:
                raise SystemExit("Streaming window must be between 0.5 and 9 seconds")
            expected_bytes = playback_frames * 2 * np.dtype("<f4").itemsize
            packed_gains = read_exact(sys.stdin.buffer, gain_bytes)
            if not packed_gains:
                raise SystemExit("Missing gains on streaming input")
            if len(packed_gains) != gain_bytes:
                raise SystemExit("Incomplete gain frame on streaming input")
            raw = read_exact(sys.stdin.buffer, expected_bytes)
            if len(raw) != expected_bytes:
                raise SystemExit("Incomplete PCM window on streaming input")
            gains = np.frombuffer(packed_gains, dtype="<f4").astype(np.float32)
            if not np.isfinite(gains).all() or np.any(gains < 0.0) or np.any(gains > 1.0):
                raise SystemExit("Streaming gains must be finite values from 0 to 1")

            capture = np.frombuffer(raw, dtype="<f4").reshape(-1, 2).T
            # Check every sample, including the retained overlap, so a quiet
            # decay or the first attack after a pause still reaches the models.
            if np.max(np.abs(capture)) <= 1e-7:
                sys.stdout.buffer.write(raw)
                if include_voice:
                    sys.stdout.buffer.write(bytes(playback_frames * 4))
                sys.stdout.buffer.flush()
                continue
            if refiner is not None and np.all(gains == 1) and not include_voice:
                sys.stdout.buffer.write(raw)
                sys.stdout.buffer.flush()
                continue
            model_audio = np.stack([resample_poly(channel, 147, 160)
                                    for channel in capture])
            sample_count = round(playback_frames * MODEL_RATE / CAPTURE_RATE)
            if model_audio.shape[-1] < sample_count:
                model_audio = np.pad(model_audio,
                                     ((0, 0), (0, sample_count - model_audio.shape[-1])))
            model_audio = np.ascontiguousarray(model_audio[:, :sample_count], dtype=np.float32)
            coefficients = separator.nsgt(torch.from_numpy(model_audio).unsqueeze(0))
            feeds = {f"xcomplex{index}": value.detach().cpu().numpy()
                     for index, value in enumerate(coefficients)}
            estimates = separator.xumx_model.run(names, feeds)
            estimates = enforce_mixture_consistency(coefficients, estimates)
            fused = []
            for estimate in estimates:
                estimate = torch.as_tensor(estimate)
                fused.append(sum(float(gain) * estimate[index]
                                 for index, gain in enumerate(gains)))
            output = separator.insgt(fused, sample_count).detach().cpu().numpy()[0]
            if refiner is not None:
                output = refiner.mix(torch.from_numpy(model_audio), gains, torch.from_numpy(output)).numpy()
            playback_channels = np.stack([
                resample_poly(channel, 160, 147) for channel in output
            ])
            if playback_channels.shape[-1] < playback_frames:
                playback_channels = np.pad(
                    playback_channels,
                    ((0, 0), (0, playback_frames - playback_channels.shape[-1])))
            playback = np.ascontiguousarray(
                playback_channels[:, :playback_frames].T.reshape(-1), dtype="<f4")
            sys.stdout.buffer.write(raw if refiner is not None and np.all(gains == 1) else playback.tobytes())
            if include_voice:
                voice = separator.insgt([estimate[1] for estimate in estimates], sample_count)
                mono = voice.detach().cpu().numpy()[0].mean(axis=0)
                mono = resample_poly(mono, 160, 147)[:playback_frames]
                sys.stdout.buffer.write(np.asarray(mono, dtype="<f4").tobytes())
            sys.stdout.buffer.flush()
        return

    raw = sys.stdin.buffer.read(expected_bytes)
    if len(raw) != expected_bytes:
        raise SystemExit(f"Incomplete PCM window: got {len(raw)} of {expected_bytes} bytes")

    capture_interleaved = np.frombuffer(raw, dtype="<f4")
    capture = capture_interleaved.reshape(-1, 2).T
    input_rms = rms(capture)

    resample_start = time.perf_counter()
    model_audio = np.stack([resample_poly(channel, 147, 160) for channel in capture])
    sample_count = round(args.seconds * MODEL_RATE)
    if model_audio.shape[-1] < sample_count:
        model_audio = np.pad(model_audio, ((0, 0), (0, sample_count - model_audio.shape[-1])))
    model_audio = np.ascontiguousarray(model_audio[:, :sample_count], dtype=np.float32)
    resample_s = time.perf_counter() - resample_start
    tensor = torch.from_numpy(model_audio).unsqueeze(0)

    inference_start = time.perf_counter()
    coefficients = separator.nsgt(tensor)
    transform_s = time.perf_counter() - inference_start
    onnx_start = time.perf_counter()
    names = [f"ycomplex{index}" for index in range(70)]
    feeds = {f"xcomplex{index}": value.detach().cpu().numpy()
             for index, value in enumerate(coefficients)}
    estimates = separator.xumx_model.run(names, feeds)
    estimates = enforce_mixture_consistency(coefficients, estimates)
    onnx_s = time.perf_counter() - onnx_start
    if args.emit_compare:
        variants = [
            ("Mezcla completa", (1.0, 1.0, 1.0, 1.0)),
            ("Sin batería", (1.0, 1.0, 1.0, 0.0)),
            ("Sin bajo", (0.0, 1.0, 1.0, 1.0)),
            ("Sin voz", (1.0, 0.0, 1.0, 1.0)),
        ]
    else:
        variants = [("Mezcla filtrada", tuple(args.gains))]

    inverse_s = 0.0
    playback_resample_s = 0.0
    playback_frames = round(args.seconds * CAPTURE_RATE) if (args.emit_pcm or args.emit_compare) else 0
    playback_blobs = []
    variant_reports = []
    for label, gains in variants:
        inverse_start = time.perf_counter()
        fused = []
        for estimate in estimates:
            estimate = torch.as_tensor(estimate)
            fused.append(sum(gain * estimate[index] for index, gain in enumerate(gains)))
        output = separator.insgt(fused, sample_count)
        inverse_s += time.perf_counter() - inverse_start
        output_np = output.detach().cpu().numpy()
        variant_reports.append({"name": label, "gains_bass_vocals_other_drums": list(gains),
                                "rms": round(rms(output_np), 6),
                                "finite": bool(np.isfinite(output_np).all())})
        if args.emit_pcm or args.emit_compare:
            playback_resample_start = time.perf_counter()
            playback_channels = np.stack([
                resample_poly(channel, 160, 147) for channel in output_np[0]
            ])
            if playback_channels.shape[-1] < playback_frames:
                playback_channels = np.pad(playback_channels, ((0, 0), (0, playback_frames - playback_channels.shape[-1])))
            playback_channels = np.ascontiguousarray(playback_channels[:, :playback_frames], dtype=np.float32)
            playback_interleaved = playback_channels.T.reshape(-1)
            playback_blobs.append(playback_interleaved.astype("<f4", copy=False).tobytes())
            playback_resample_s += time.perf_counter() - playback_resample_start

    total_s = transform_s + onnx_s + inverse_s
    report = {
        "model": "xumx-SliCQ v2 ONNX CPU",
        "mixture_consistency": True,
        "model_sha256": digest,
        "capture_rate_hz": CAPTURE_RATE,
        "model_rate_hz": MODEL_RATE,
        "audio_seconds": args.seconds,
        "threads": args.threads,
        "stem_gains_bass_vocals_other_drums": list(args.gains),
        "model_load_seconds": round(model_load_s, 4),
        "resample_seconds": round(resample_s, 4),
        "nsgt_seconds": round(transform_s, 4),
        "onnx_seconds": round(onnx_s, 4),
        "inverse_seconds": round(inverse_s, 4),
        "playback_resample_seconds": round(playback_resample_s, 4),
        "inference_seconds": round(total_s, 4),
        "rtf": round(total_s / args.seconds, 4),
        "playback_pipeline_rtf": round((total_s + playback_resample_s) / args.seconds, 4),
        "input_rms": round(input_rms, 6),
        "remix_rms": variant_reports[-1]["rms"] if not args.emit_compare else None,
        "output_finite": all(item["finite"] for item in variant_reports),
        "comparison_variants": variant_reports if args.emit_compare else None,
        "playback_rate_hz": CAPTURE_RATE if (args.emit_pcm or args.emit_compare) else None,
        "playback_frames": playback_frames if (args.emit_pcm or args.emit_compare) else None,
        "peak_rss_mb": (round(resource.getrusage(resource.RUSAGE_SELF).ru_maxrss / (1024 * 1024), 1)
                        if sys.platform != "win32" else None),
        "note": "Single captured window, RAM only. No PCM or stems written to disk.",
    }
    print(json.dumps(report, indent=2), flush=True)
    if playback_blobs:
        if args.emit_compare:
            sys.stdout.buffer.write(len(playback_blobs).to_bytes(8, byteorder="big"))
            for playback_pcm in playback_blobs:
                sys.stdout.buffer.write(len(playback_pcm).to_bytes(8, byteorder="big"))
                sys.stdout.buffer.write(playback_pcm)
        else:
            playback_pcm = playback_blobs[0]
            sys.stdout.buffer.write(len(playback_pcm).to_bytes(8, byteorder="big"))
            sys.stdout.buffer.write(playback_pcm)
        sys.stdout.buffer.flush()


if __name__ == "__main__":
    main()
