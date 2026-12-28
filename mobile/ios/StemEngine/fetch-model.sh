#!/usr/bin/env bash
set -eu
# Explicit optional model setup, never downloads tracks or audio.
dir="$(cd "$(dirname "$0")" && pwd)"
name=demucs_htdemucs_6s_s39_fp16w_ca.onnx
revision=953d0a9e46fd364860c9413ee4c7a9aa4fbcae4b
sha=761501fb6448709414eb4ce13d67dbd2866de165c94770c7d893d63b9ba0c2d1
mkdir -p "$dir/models"
dest="$dir/models/$name"
if test -f "$dest" && printf '%s  %s\n' "$sha" "$dest" | shasum -a 256 -c -; then exit 0; fi
tmp="$(mktemp "$dir/models/.htdemucs.XXXXXX")"
trap 'rm -f "$tmp"' EXIT
curl --fail --location --silent --show-error --retry 3 \
  "https://huggingface.co/Andremi/audioweb-models/resolve/$revision/$name" -o "$tmp"
printf '%s  %s\n' "$sha" "$tmp" | shasum -a 256 -c -
mv -f "$tmp" "$dest"
