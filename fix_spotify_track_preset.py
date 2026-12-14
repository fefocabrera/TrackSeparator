#!/usr/bin/env python3
"""Remove orphaned return-track sends from the one-track Ableton set."""

import gzip
import sys
import xml.etree.ElementTree as ET
from pathlib import Path


def fix(path: Path) -> None:
    original = path.read_bytes()
    root = ET.fromstring(gzip.decompress(original))
    tracks = root.findall(".//LiveSet/Tracks/AudioTrack")
    if len(tracks) != 1:
        raise ValueError(f"expected one audio track, found {len(tracks)}")
    mixer = tracks[0].find("DeviceChain/Mixer")
    if mixer is None:
        raise ValueError("audio track mixer missing")
    sends = mixer.find("Sends")
    if sends is not None:
        for child in list(sends):
            sends.remove(child)
    encoded = ET.tostring(root, encoding="utf-8", xml_declaration=True)
    path.write_bytes(gzip.compress(encoded, compresslevel=9, mtime=0))

    # Read back and verify the exact Ableton complaint is fixed structurally.
    check_root = ET.fromstring(gzip.decompress(path.read_bytes()))
    track = check_root.find(".//LiveSet/Tracks/AudioTrack")
    remaining = track.find("DeviceChain/Mixer/Sends")
    if remaining is not None and list(remaining):
        raise ValueError("orphaned send knobs remain")
    print(f"fixed {path}")


if __name__ == "__main__":
    for argument in sys.argv[1:]:
        fix(Path(argument))
