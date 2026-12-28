"""Create a Windows beta ZIP from local model weights and the HTDemucs runtime."""
import argparse
import hashlib
from pathlib import Path
from zipfile import ZIP_DEFLATED, ZIP_STORED, ZipFile

from prepare_six_model import LICENSES, MODEL_SHA256, SIX_MODEL, matches

folder = Path(__file__).resolve().parent
prototype = folder.parent / "streaming-prototype"
models = prototype / "models"
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--models", type=Path, default=models)
parser.add_argument("--ht-runtime", type=Path, required=True)
parser.add_argument("--guide-runtime", type=Path, required=True,
                    help="Directory with guide_voice.exe and whisper.cpp LICENSE")
parser.add_argument("--madmom-source", type=Path, required=True,
                    help="Checkout of madmom-infer including its notices")
parser.add_argument("--output", type=Path, help="Optional destination ZIP")
parser.add_argument("--without-six-stems", action="store_true",
                    help="Build a legacy bundle without the optional 6s model")
args = parser.parse_args()
models = args.models
worker = prototype / "quality-beta" / "separate_hybrid_xumx.py"
model = models / "xumx_slicq_v2.onnx"
expected = "1f0cf2e927a63127ed38337b44a28cc1ce36124ceccf3f85c8b8cc9f1bd718a1"
if hashlib.sha256(model.read_bytes()).hexdigest() != expected:
    raise SystemExit("El archivo ONNX no coincide con el modelo esperado.")

if not args.without_six_stems:
    assets = [(models / SIX_MODEL, MODEL_SHA256)]
    assets += [(models / "six-licenses" / name, digest) for name, digest in LICENSES.values()]
    for path, digest in assets:
        if not matches(path, digest):
            raise SystemExit(f"Falta o no coincide {path}. Ejecutá prepare_six_model.py antes de empaquetar.")

output = folder / "output"
output.mkdir(exist_ok=True)
version = (folder / "VERSION").read_text().strip()
target = args.output or output / f"Live-Track-Separator-Windows-{version}.zip"
target.parent.mkdir(parents=True, exist_ok=True)
with ZipFile(target, "w", compression=ZIP_DEFLATED) as archive:
    for name in ("app.py", "audio_routing.py", "live_guide.py", "karaoke.py", "requirements.txt", "Start.cmd",
                 "README.md", "VERSION"):
        archive.write(folder / name, name)
    archive.write(worker, worker.name)
    for name in ("separation_modes.json", "refine.py", "openunmix_core.py", "guide_worker.py",
                 "reference_lyrics.py", "guide_metadata.py"):
        archive.write(worker.with_name(name), name)
    archive.write(models / "xumx_slicq_v2.json", "models/xumx_slicq_v2.json")
    archive.write(model, "models/xumx_slicq_v2.onnx", compress_type=ZIP_STORED)
    whisper_model = "ggml-base-q5_1.bin"
    archive.write(models / whisper_model, f"models/{whisper_model}", compress_type=ZIP_STORED)
    for name in ("chroma_dnn.pkl", "chords_dccrf.pkl", "LICENSE"):
        archive.write(models / "guide" / name, f"models/guide/{name}")
    archive.write(args.guide_runtime / "guide_voice.exe", "whisper/guide_voice.exe")
    archive.write(args.guide_runtime / "LICENSE", "licenses/whisper.cpp-LICENSE")
    for name in ("LICENSE", "NOTICE"):
        archive.write(args.madmom_source / name, f"licenses/madmom-infer-{name}")
    for source in (args.madmom_source / "madmom_infer").rglob("*"):
        if source.is_file() and "__pycache__" not in source.parts:
            archive.write(source, source.relative_to(args.madmom_source).as_posix())
    for name in ("bass-8d85a5bd.pth", "vocals-b62c91ce.pth", "other-b52fbbf7.pth",
                 "drums-9619578f.pth", "LICENSE"):
        archive.write(models / "refined" / name, f"models/refined/{name}")
    ht_model = "htdemucs-42M-v1.0-F16.gguf"
    archive.write(models / ht_model, f"models/{ht_model}", compress_type=ZIP_STORED)
    if not args.without_six_stems:
        archive.write(models / SIX_MODEL, f"models/{SIX_MODEL}", compress_type=ZIP_STORED)
        for name, _ in LICENSES.values():
            archive.write(models / "six-licenses" / name, f"licenses/{name}")
    for runtime_file in args.ht_runtime.iterdir():
        if runtime_file.suffix.lower() == ".dll" or runtime_file.name in (
                "htdemucs_sample_worker.exe", "BUILD-INFO.json", "THIRD_PARTY_NOTICES.md",
                "RUNTIME_README.md") or runtime_file.name.startswith("LICENSE"):
            archive.write(runtime_file, f"htdemucs/{runtime_file.name}")
    archive.write(folder / "XUMX-LICENSE.txt", "licenses/XUMX-LICENSE.txt")
with ZipFile(target) as archive:
    invalid = archive.testzip()
    if invalid:
        raise SystemExit(f"No se pudo verificar {invalid}.")
print(target)
