#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
"$ROOT/streaming-prototype/macos-capture-probe/build.sh"
cd "$ROOT"
exec "$ROOT/streaming-prototype/macos-capture-probe/output/SpotifyCaptureProbe" "$@"
