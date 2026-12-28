"""Fetch only the immutable, MIT-licensed six-stem model and attribution files."""
import argparse
import hashlib
import shutil
from pathlib import Path
from tempfile import NamedTemporaryFile
from urllib.request import urlopen

BASE = "https://huggingface.co/thepatch/htdemucs-GGUF/resolve/2108da44a1102a16b96046977fd4c079435a072c"
SIX_MODEL = "htdemucs_6s-27M-v1.0-F16.gguf"
MODEL_SHA256 = "37f766646feb272ab022d83f054f0d395f7326915b3edd72535adb7c432aba13"
LICENSES = {
    "LICENSE": ("HTDemucs-6s-LICENSE.txt", "cf9b17822d1fcd4ff32ccbe14183386fb3adf6f2ff92dc184130823f7fc28173"),
    "NOTICE": ("HTDemucs-6s-NOTICE.txt", "173fee5805749b00493bfd1375296cef86bdb620d4f30226deefaf9a7eb38254"),
}


def matches(path, sha256):
    if not path.is_file():
        return False
    with path.open("rb") as source:
        return hashlib.file_digest(source, "sha256").hexdigest() == sha256


def fetch(name, path, sha256):
    if matches(path, sha256):
        return
    path.parent.mkdir(parents=True, exist_ok=True)
    # Do not leave an incomplete file named like a valid model.
    with NamedTemporaryFile(dir=path.parent, prefix=path.name, suffix=".partial", delete=False) as output:
        temporary = Path(output.name)
    try:
        with urlopen(f"{BASE}/{name}", timeout=120) as source, temporary.open("wb") as output:
            shutil.copyfileobj(source, output)
        if not matches(temporary, sha256):
            raise RuntimeError(f"SHA-256 incorrecto: {name}")
        temporary.replace(path)
    finally:
        temporary.unlink(missing_ok=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--models", required=True, type=Path)
    parser.add_argument("--licenses", required=True, type=Path)
    args = parser.parse_args()
    fetch(SIX_MODEL, args.models / SIX_MODEL, MODEL_SHA256)
    for source, (name, sha256) in LICENSES.items():
        fetch(source, args.licenses / name, sha256)
    print("Modelo HTDemucs 6s y atribución MIT verificados.")


if __name__ == "__main__":
    main()
