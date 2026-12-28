#!/bin/sh
# Fetch only the MIT-licensed six-stem model weights and attribution at build time.
# Never download audio or execute any code from the model repository.
set -eu

PROJECT=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
ROOT=$(CDPATH= cd -- "$PROJECT/../.." && pwd)
DEST="$ROOT/streaming-prototype/models/htdemucs"
OFFLINE=0
if [ "${1:-}" = "--offline" ]; then OFFLINE=1; shift; fi
if [ "$#" -gt 1 ]; then
  printf 'Usage: %s [--offline] [model directory]\n' "$0" >&2
  exit 2
fi
if [ "$#" = 1 ]; then DEST=$1; fi
BASE="https://huggingface.co/thepatch/htdemucs-GGUF/resolve/2108da44a1102a16b96046977fd4c079435a072c"
MODEL="htdemucs_6s-27M-v1.0-F16.gguf"

verify() {
  [ -f "$1" ] || return 1
  if command -v shasum >/dev/null 2>&1; then
    actual=$(shasum -a 256 "$1" | awk '{print $1}')
  else
    actual=$(sha256sum "$1" | awk '{print $1}')
  fi
  [ "$actual" = "$2" ]
}

prepare() {
  remote=$1; name=$2; expected=$3
  if verify "$DEST/$name" "$expected"; then return 0; fi
  if [ "$OFFLINE" = 1 ]; then return 1; fi
  if [ -e "$DEST/$name" ]; then
    printf 'Invalid checksum, refusing to overwrite %s.\n' "$DEST/$name" >&2
    return 1
  fi
  mkdir -p "$DEST"
  tmp=$(mktemp "$DEST/.htdemucs-six.XXXXXXXX")
  trap 'rm -f "$tmp"' EXIT
  trap 'exit 1' HUP INT TERM
  curl --fail --silent --show-error --location --retry 2 --proto '=https' --proto-redir '=https' "$BASE/$remote" -o "$tmp"
  if ! verify "$tmp" "$expected"; then
    printf 'Invalid checksum for downloaded %s\n' "$name" >&2
    return 1
  fi
  mv "$tmp" "$DEST/$name"
  trap - EXIT HUP INT TERM
}

prepare "$MODEL" "$MODEL" 37f766646feb272ab022d83f054f0d395f7326915b3edd72535adb7c432aba13
prepare LICENSE htdemucs6-LICENSE cf9b17822d1fcd4ff32ccbe14183386fb3adf6f2ff92dc184130823f7fc28173
prepare NOTICE htdemucs6-NOTICE 173fee5805749b00493bfd1375296cef86bdb620d4f30226deefaf9a7eb38254
printf 'HTDemucs 6s model and MIT attribution verified.\n'
