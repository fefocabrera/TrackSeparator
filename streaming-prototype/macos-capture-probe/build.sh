#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
PROJECT="$ROOT/streaming-prototype/macos-capture-probe"
BIN="$PROJECT/output/SpotifyCaptureProbe"
SDK_CACHE="${TRACKSEPARATOR_SWIFT_CACHE:-/private/tmp/swift-module-cache}"

mkdir -p "$PROJECT/output" "$SDK_CACHE"
swiftc \
  -parse-as-library \
  -module-cache-path "$SDK_CACHE" \
  -sdk /Library/Developer/CommandLineTools/SDKs/MacOSX15.4.sdk \
  -target x86_64-apple-macosx14.0 \
  -framework AVFoundation \
  -framework CoreMedia \
  -framework ScreenCaptureKit \
  "$PROJECT/CaptureProbe.swift" \
  -o "$BIN"
printf 'Prueba lista: %s\n' "$BIN"
