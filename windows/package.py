"""Create a Windows beta ZIP using the local, previously downloaded XUMX model."""
import hashlib
from pathlib import Path
from zipfile import ZIP_DEFLATED, ZIP_STORED, ZipFile

folder = Path(__file__).resolve().parent
prototype = folder.parent / "streaming-prototype"
models = prototype / "models"
worker = prototype / "quality-beta" / "separate_hybrid_xumx.py"
model = models / "xumx_slicq_v2.onnx"
expected = "1f0cf2e927a63127ed38337b44a28cc1ce36124ceccf3f85c8b8cc9f1bd718a1"
if hashlib.sha256(model.read_bytes()).hexdigest() != expected:
    raise SystemExit("El archivo ONNX no coincide con el modelo esperado.")

output = folder / "output"
output.mkdir(exist_ok=True)
target = output / "Spotify-Stem-Filter-Windows-0.1.0-Beta.zip"
with ZipFile(target, "w", compression=ZIP_DEFLATED) as archive:
    for name in ("app.py", "requirements.txt", "Start.cmd", "README.md"):
        archive.write(folder / name, name)
    archive.write(worker, worker.name)
    archive.write(models / "xumx_slicq_v2.json", "models/xumx_slicq_v2.json")
    archive.write(model, "models/xumx_slicq_v2.onnx", compress_type=ZIP_STORED)
    archive.write(folder / "XUMX-LICENSE.txt", "licenses/XUMX-LICENSE.txt")
with ZipFile(target) as archive:
    invalid = archive.testzip()
    if invalid:
        raise SystemExit(f"No se pudo verificar {invalid}.")
print(target)
