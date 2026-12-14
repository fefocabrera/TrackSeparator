#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
PROJECT="$ROOT/streaming-prototype/macos-capture-probe"
OUTPUT="$PROJECT/output"
APP="$OUTPUT/SpotifyStemFilter.app"
CONTENTS="$APP/Contents"
MACOS="$CONTENTS/MacOS"
SDK=/Library/Developer/CommandLineTools/SDKs/MacOSX15.4.sdk
SDK_CACHE="${TRACKSEPARATOR_SWIFT_CACHE:-/private/tmp/swift-module-cache}"

mkdir -p "$MACOS" "$SDK_CACHE"
mkdir -p "$CONTENTS/Resources/models"
cp "$ROOT/streaming-prototype/models/xumx_slicq_v2.onnx" \
  "$CONTENTS/Resources/models/xumx_slicq_v2.onnx"
cp "$ROOT/streaming-prototype/models/xumx_slicq_v2.json" \
  "$CONTENTS/Resources/models/xumx_slicq_v2.json"
clang++ -std=c++20 -O2 -target x86_64-apple-macosx15.0 \
  -c "$PROJECT/StereoRing.cpp" -o "$MACOS/StereoRing.o"
clang++ -std=c++20 -O2 -fobjc-arc -target x86_64-apple-macosx15.0 \
  -I"$PROJECT" -c "$PROJECT/CoreAudioTapBridge.mm" \
  -o "$MACOS/CoreAudioTapBridge.o"
swiftc -parse-as-library -swift-version 5 \
  -module-cache-path "$SDK_CACHE" -sdk "$SDK" \
  -target x86_64-apple-macosx15.0 \
  -framework AppKit -framework AVFoundation -framework AudioToolbox \
  -framework CoreAudio -lc++ \
  "$PROJECT/SpotifyStemBeta.swift" "$MACOS/StereoRing.o" \
  "$MACOS/CoreAudioTapBridge.o" \
  -o "$MACOS/SpotifyStemFilter"

cat > "$CONTENTS/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>SpotifyStemFilter</string>
  <key>CFBundleIdentifier</key><string>com.trackseparator.SpotifyStemFilterBeta</string>
  <key>CFBundleName</key><string>Spotify Stem Filter Beta</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleVersion</key><string>0.2.0</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSAudioCaptureUsageDescription</key>
  <string>Spotify Stem Filter captures only Spotify audio to separate bass, vocals, other instruments, and drums for practice. Audio is processed locally in memory and is not saved.</string>
</dict>
</plist>
PLIST

printf 'APPL????' > "$CONTENTS/PkgInfo"
codesign --force --deep --sign - --timestamp=none "$APP"
printf 'Beta app lista: %s\n' "$APP"
