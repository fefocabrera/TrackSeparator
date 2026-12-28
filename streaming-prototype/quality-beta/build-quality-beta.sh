#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
PROJECT="$ROOT/streaming-prototype/quality-beta"
STEMS="$ROOT/streaming-prototype/vendor/stems.cpp"
VERSION=$(cat "$PROJECT/app-version.txt")
APP="$PROJECT/output/Live Track Separator $VERSION Beta.app"
CONTENTS="$APP/Contents"
MACOS="$CONTENTS/MacOS"
SDK=/Library/Developer/CommandLineTools/SDKs/MacOSX15.4.sdk
SDK_CACHE="${TRACKSEPARATOR_SWIFT_CACHE:-/private/tmp/swift-module-cache}"

mkdir -p "$MACOS" "$CONTENTS/Resources/models" "$CONTENTS/Frameworks" "$SDK_CACHE"
cp "$ROOT/streaming-prototype/models/htdemucs/htdemucs-42M-v1.0-F16.gguf" \
  "$CONTENTS/Resources/models/htdemucs-42M-v1.0-F16.gguf"
# Standard offline builds are unchanged. A release including the optional
# six-track mode explicitly opts in to provisioning the pinned extra weights.
SIX_DIR="$ROOT/streaming-prototype/models/htdemucs"
SIX_MODEL="htdemucs_6s-27M-v1.0-F16.gguf"
case "${TRACKSEPARATOR_INCLUDE_SIX:-auto}" in
  1) sh "$PROJECT/prepare-six-stem-model.sh" "$SIX_DIR"; SIX_READY=1 ;;
  0) SIX_READY=0 ;;
  auto)
    if sh "$PROJECT/prepare-six-stem-model.sh" --offline "$SIX_DIR"; then SIX_READY=1
    else SIX_READY=0; printf 'Optional six-stem model not cached (TRACKSEPARATOR_INCLUDE_SIX=1 to include).\n'; fi ;;
  *) printf 'TRACKSEPARATOR_INCLUDE_SIX must be auto, 0, or 1.\n' >&2; exit 2 ;;
esac
if [ "$SIX_READY" = 1 ]; then
  cp "$SIX_DIR/$SIX_MODEL" "$SIX_DIR/htdemucs6-LICENSE" "$SIX_DIR/htdemucs6-NOTICE" "$CONTENTS/Resources/models/"
else
  rm -f "$CONTENTS/Resources/models/$SIX_MODEL" "$CONTENTS/Resources/models/htdemucs6-LICENSE" "$CONTENTS/Resources/models/htdemucs6-NOTICE"
fi
cp "$ROOT/streaming-prototype/models/xumx_slicq_v2.onnx" \
  "$CONTENTS/Resources/models/xumx_slicq_v2.onnx"
cp "$ROOT/streaming-prototype/models/xumx_slicq_v2.json" \
  "$CONTENTS/Resources/models/xumx_slicq_v2.json"
mkdir -p "$CONTENTS/Resources/models/refined"
for weight in bass-8d85a5bd drums-9619578f vocals-b62c91ce other-b52fbbf7; do
  cp "$ROOT/streaming-prototype/models/refined/$weight.pth" "$CONTENTS/Resources/models/refined/"
done
cp "$ROOT/streaming-prototype/models/refined/LICENSE" "$CONTENTS/Resources/models/refined/"
WHISPER="$ROOT/streaming-prototype/vendor/whisper.cpp"
LIB="$WHISPER/build/ggml/src"
clang++ -std=c++17 -O2 -I"$WHISPER/include" -I"$WHISPER/ggml/include" "$PROJECT/guide_voice.cpp" \
  "$WHISPER/build/src/libwhisper.a" "$LIB/libggml.a" "$LIB/libggml-cpu.a" \
  "$LIB/ggml-blas/libggml-blas.a" "$LIB/libggml-base.a" -framework Accelerate -o "$MACOS/guide_voice"
cp "$ROOT/streaming-prototype/models/ggml-base-q5_1.bin" "$CONTENTS/Resources/models/"
if [ -d "$ROOT/streaming-prototype/models/guide" ]; then
  cp -R "$ROOT/streaming-prototype/models/guide" "$CONTENTS/Resources/models/"
fi
cp -R "$ROOT/streaming-prototype/vendor/madmom-infer/madmom_infer" "$CONTENTS/Resources/"
cp "$PROJECT/guide_worker.py" "$CONTENTS/Resources/"
cp "$PROJECT/reference_lyrics.py" "$PROJECT/guide_metadata.py" "$CONTENTS/Resources/"
cp "$PROJECT/refine.py" "$PROJECT/openunmix_core.py" "$CONTENTS/Resources/"
cp "$PROJECT/separate_hybrid_xumx.py" "$CONTENTS/Resources/separate_hybrid_xumx.py"
cp "$PROJECT/separation_modes.json" "$CONTENTS/Resources/"
cp "$STEMS/build/bin/libstems.dylib" "$CONTENTS/Frameworks/libstems.dylib"

clang++ -std=c++17 -O2 -target x86_64-apple-macosx15.0 \
  -I"$STEMS/src" "$PROJECT/htdemucs_sample_worker.cpp" -ldl \
  -o "$MACOS/htdemucs_sample_worker"
clang++ -std=c++20 -O2 -target x86_64-apple-macosx15.0 \
  -c "$PROJECT/StereoRing.cpp" -o "$MACOS/StereoRing.o"
clang++ -std=c++20 -O2 -fobjc-arc -target x86_64-apple-macosx15.0 \
  -I"$PROJECT" -c "$PROJECT/CoreAudioTapBridgeQuality.mm" \
  -o "$MACOS/CoreAudioTapBridgeQuality.o"
swiftc -parse-as-library -swift-version 5 \
  -module-cache-path "$SDK_CACHE" -sdk "$SDK" \
  -target x86_64-apple-macosx15.0 \
  -framework AppKit -framework AVFoundation -framework AudioToolbox \
  -framework Speech -framework CoreAudio -framework ShazamKit -lc++ \
  "$PROJECT/SongGuide.swift" "$PROJECT/SpotifyStemQualityBeta.swift" "$MACOS/StereoRing.o" \
  "$MACOS/CoreAudioTapBridgeQuality.o" \
  -o "$MACOS/SpotifyStemFilter2Beta"

cat > "$CONTENTS/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>SpotifyStemFilter2Beta</string>
  <key>CFBundleIdentifier</key><string>com.trackseparator.SpotifyStemFilterV329Beta</string>
  <key>CFBundleName</key><string>Live Track Separator $VERSION Beta</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSSpeechRecognitionUsageDescription</key><string>Reconocer la letra de la música que elegís analizar.</string>
  <key>NSAppleEventsUsageDescription</key><string>Leer el título y el artista de Spotify para buscar la letra sincronizada cuando habilitás el catálogo.</string>
  <key>NSAudioCaptureUsageDescription</key>
  <string>Captura y silencia el audio de Spotify y procesos de Safari para separar instrumentos. Ableton y las demás aplicaciones quedan fuera; la canción no se guarda.</string>
</dict>
</plist>
PLIST

rm -f "$MACOS/StereoRing.o" "$MACOS/CoreAudioTapBridgeQuality.o"
printf 'APPL????' > "$CONTENTS/PkgInfo"
if [ -n "${TRACKSEPARATOR_SIGN_IDENTITY:-}" ] && [ -n "${TRACKSEPARATOR_ENTITLEMENTS:-}" ]; then
  codesign --force --sign "$TRACKSEPARATOR_SIGN_IDENTITY" --entitlements "$TRACKSEPARATOR_ENTITLEMENTS" --timestamp=none "$APP"
else
  codesign --force --deep --sign "${TRACKSEPARATOR_SIGN_IDENTITY:--}" --timestamp=none "$APP"
fi
printf 'App beta %s lista: %s\n' "$VERSION" "$APP"
