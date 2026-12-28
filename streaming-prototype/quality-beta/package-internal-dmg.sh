#!/bin/sh
set -eu

PROJECT=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
ROOT=$(CDPATH= cd -- "$PROJECT/../.." && pwd)
OUTPUT="$PROJECT/output"
RUNTIME="$ROOT/stemgenrt/.runtime"
PACKAGES="$ROOT/stemgenrt/.venv-benchmark/lib/python3.12/site-packages"

sh "$PROJECT/build-quality-beta.sh"
VERSION=$(cat "$PROJECT/app-version.txt")
SOURCE="$OUTPUT/Live Track Separator $VERSION Beta.app"
NAME=$(basename "$SOURCE" .app)
STAGE=$(mktemp -d "${TMPDIR:-/tmp}/trackseparator-dmg.XXXXXXXX")
trap 'rm -rf "$STAGE"' EXIT
APP="$STAGE/$NAME.app"
ditto "$SOURCE" "$APP"

FRAMEWORKS="$APP/Contents/Frameworks"
RESOURCES="$APP/Contents/Resources"
rsync -a --exclude='__pycache__' --exclude='*.pyc' \
  "$RUNTIME/Python.framework" "$FRAMEWORKS/"
mkdir -p "$RESOURCES/python-packages" "$RESOURCES/guide-cache"
rsync -a --exclude='__pycache__' --exclude='*.pyc' --exclude='*_editable*.pth' \
  --exclude='direct_url.json' "$PACKAGES/" "$RESOURCES/python-packages/"
rsync -a "$ROOT/streaming-prototype/models/guide-cache/madmom_infer" "$RESOURCES/guide-cache/"
find "$RESOURCES" -name '*.pyc' -delete
cp "$ROOT/streaming-prototype/vendor/madmom-infer/LICENSE" "$RESOURCES/madmom-infer-LICENSE"
cp "$ROOT/streaming-prototype/vendor/madmom-infer/NOTICE" "$RESOURCES/madmom-infer-NOTICE"

codesign --force --deep --sign "${TRACKSEPARATOR_SIGN_IDENTITY:--}" --timestamp=none "$APP"
if [ -n "${TRACKSEPARATOR_SIGN_IDENTITY:-}" ] && [ -n "${TRACKSEPARATOR_ENTITLEMENTS:-}" ]; then
  codesign --force --sign "$TRACKSEPARATOR_SIGN_IDENTITY" --entitlements "$TRACKSEPARATOR_ENTITLEMENTS" --timestamp=none "$APP"
fi
codesign --verify --deep --strict "$APP"

# Run the bundled worker with a different working directory and a clean environment.
PYTHONHOME="$FRAMEWORKS/Python.framework/Versions/3.12"
cd "$STAGE"
env -i PATH=/usr/bin:/bin PYTHONHOME="$PYTHONHOME" DYLD_FRAMEWORK_PATH="$FRAMEWORKS" \
  PYTHONPATH="$RESOURCES:$RESOURCES/python-packages" PYTHONDONTWRITEBYTECODE=1 \
  PYTHONNOUSERSITE=1 XDG_CACHE_HOME="$RESOURCES/guide-cache" \
  "$PYTHONHOME/bin/python3.12" - "$RESOURCES" "$PROJECT/smoke_htdemucs6.py" <<'PY'
from pathlib import Path
import math
import struct
import subprocess
import sys

from madmom_infer.audio.chroma import DeepChromaProcessor
from madmom_infer.features.chords import DeepChromaChordRecognitionProcessor

resources = Path(sys.argv[1])
DeepChromaProcessor()
DeepChromaChordRecognitionProcessor()
subprocess.run(
    [str(resources.parent / "MacOS" / "guide_voice"),
     str(resources / "models" / "ggml-base-q5_1.bin"), "es"],
    input=b"", check=True, timeout=60,
)
frames = 96000
samples = [0.1 * math.sin(2 * math.pi * 220 * (index // 2) / 48000)
           for index in range(frames * 2)]
payload = struct.pack("<I4f", frames, 1, 1, 1, 0) + struct.pack("<%df" % len(samples), *samples)
worker = subprocess.run(
    [sys.executable, str(resources / "separate_hybrid_xumx.py"),
     "--model-dir", str(resources / "models"), "--seconds", "2",
     "--threads", "2", "--stream", "--refine"],
    input=payload, capture_output=True, timeout=120,
)
assert worker.returncode == 0, worker.stderr.decode()
_, marker, result = worker.stdout.partition(b"MODEL_READY\t")
assert marker, "El separador no confirmó que estuviera listo"
_, pcm = result.split(b"\n", 1)
assert len(pcm) == frames * 8 and any(pcm), "El separador no devolvió el audio esperado"
six_model = resources / "models" / "htdemucs_6s-27M-v1.0-F16.gguf"
if six_model.is_file():
    subprocess.run(
        [sys.executable, sys.argv[2],
         str(resources.parent / "MacOS" / "htdemucs_sample_worker"),
         str(resources.parent / "Frameworks" / "libstems.dylib"), str(six_model)],
        check=True, timeout=200,
    )
print("Entorno local, modelos de acordes, Whisper y separador verificados.")
PY

ln -s /Applications "$STAGE/Applications"
# Copy only the first-run instructions into the disk image.
awk '/^## Instalación interna en macOS$/ { show=1 } show && /^## Dependencias locales$/ { exit } show' \
  "$ROOT/README.md" > "$STAGE/LEEME.md"
DMG="$OUTPUT/$NAME - Uso interno.dmg"
hdiutil create -ov -format UDZO -volname "$NAME" -srcfolder "$STAGE" "$DMG"
hdiutil verify "$DMG"
