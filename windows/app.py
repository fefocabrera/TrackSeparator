"""Windows audio front end for the shared TrackSeparator worker."""
from contextlib import ExitStack
import os
from pathlib import Path
from queue import Empty, Full, Queue
import struct
import subprocess
import sys
from threading import Event, Lock, Thread
import tkinter as tk
from tkinter import ttk

import numpy as np
import sounddevice as sd

RATE = 48000
HOP = RATE
WINDOW = 2 * HOP
CHANNELS = 2
ROOT = Path(__file__).resolve().parent
WORKER = ROOT / "separate_hybrid_xumx.py"
MODELS = ROOT / "models"
if not WORKER.exists():
    worker_folder = ROOT.parent / "streaming-prototype"
    WORKER = worker_folder / "quality-beta" / WORKER.name
    MODELS = worker_folder / "models"


def wasapi_devices():
    devices = sd.query_devices()
    hosts = sd.query_hostapis()
    return [(idx, device) for idx, device in enumerate(devices)
            if "wasapi" in hosts[device["hostapi"]]["name"].lower()]


def is_virtual(device):
    name = device["name"].lower()
    return "vb-audio" in name or "cable input" in name or "cable output" in name


class Session:
    def __init__(self, source, destination, delay, report):
        self.source = source
        self.destination = destination
        self.delay = delay
        self.report = report
        self.cancelled = Event()
        self.lock = Lock()
        self.gains = (1., 1., 1., 1.)
        self.process = None

    def stop(self):
        self.cancelled.set()
        with self.lock:
            if self.process is not None and self.process.poll() is None:
                self.process.terminate()

    def run(self):
        try:
            self.process_audio()
        except Exception as error:
            if not self.cancelled.is_set():
                self.report("error", str(error))
        finally:
            self.stop()
            if self.process is not None:
                try:
                    self.process.communicate(timeout=5)
                except subprocess.TimeoutExpired:
                    self.process.kill()
                    self.process.communicate()
            self.report("done", None)

    def process_audio(self):
        if not (MODELS / "xumx_slicq_v2.onnx").is_file():
            raise RuntimeError("Falta el modelo. Extraé el ZIP completo antes de iniciar.")
        self.report("status", "Cargando el separador…")
        command = [sys.executable, "-u", str(WORKER), "--model-dir", str(MODELS),
                   "--seconds", "2", "--threads", "2", "--stream"]
        startup = getattr(subprocess, "CREATE_NO_WINDOW", 0)
        env = dict(os.environ, OMP_NUM_THREADS="2", OPENBLAS_NUM_THREADS="1")
        with self.lock:
            if self.cancelled.is_set():
                return
            self.process = subprocess.Popen(command, stdin=subprocess.PIPE,
                                            stdout=subprocess.PIPE, env=env,
                                            creationflags=startup)
        worker = self.process
        while not self.cancelled.is_set():
            line = worker.stdout.readline()
            if not line:
                raise RuntimeError("El separador se cerró durante la carga. Revisá la ventana de inicio.")
            if line.startswith(b"MODEL_READY\t"):
                break
        if self.cancelled.is_set():
            return

        incoming = Queue(maxsize=48)
        outgoing = Queue(maxsize=self.delay + 5)
        errors = Queue()
        playback_ready = Event()
        running = False
        out_block = np.empty((0, CHANNELS), dtype=np.float32)
        out_index = 0

        def capture(indata, frames, timing, status):
            if self.cancelled.is_set():
                raise sd.CallbackStop
            try:
                if status.input_overflow:
                    raise Full
                incoming.put_nowait(indata.copy())
            except Full:
                errors.put("La captura se atrasó. Reiniciá el filtro o cerrá aplicaciones exigentes.")
                raise sd.CallbackAbort

        def playback(outdata, frames, timing, status):
            nonlocal out_block, out_index, running
            outdata.fill(0)
            if self.cancelled.is_set():
                raise sd.CallbackStop
            if not playback_ready.is_set():
                return
            if not running and outgoing.qsize() < self.delay:
                return
            running = True
            written = 0
            while written < frames:
                if out_index == len(out_block):
                    try:
                        out_block = outgoing.get_nowait()
                        out_index = 0
                    except Empty:
                        running = False
                        return
                count = min(frames - written, len(out_block) - out_index)
                outdata[written:written + count] = out_block[out_index:out_index + count]
                written += count
                out_index += count

        settings = sd.WasapiSettings(auto_convert=True)
        with ExitStack() as stack:
            capture_stream = stack.enter_context(sd.InputStream(
                device=self.source, samplerate=RATE, channels=CHANNELS,
                dtype="float32", blocksize=RATE // 10, callback=capture, extra_settings=settings))
            playback_stream = stack.enter_context(sd.OutputStream(
                device=self.destination, samplerate=RATE, channels=CHANNELS,
                dtype="float32", callback=playback, extra_settings=settings))
            self.report("status", "Capturando cable virtual. Preparando el audio…")
            window = np.empty((WINDOW, CHANNELS), dtype=np.float32)
            tail = None
            filled = 0
            fade = np.linspace(0, 1, HOP, dtype=np.float32)[:, None]
            while not self.cancelled.is_set():
                if not errors.empty():
                    raise RuntimeError(errors.get_nowait())
                if not capture_stream.active or not playback_stream.active:
                    raise RuntimeError("La entrada o salida se desconectó. Actualizá los dispositivos y volvé a iniciar.")
                try:
                    block = incoming.get(timeout=.2)
                except Empty:
                    continue
                end = filled + len(block)
                window[filled:end] = block
                filled = end
                if filled < WINDOW:
                    continue
                with self.lock:
                    gains = self.gains
                worker.stdin.write(struct.pack("<I4f", WINDOW, *gains))
                worker.stdin.write(window.tobytes())
                worker.stdin.flush()
                expected = WINDOW * CHANNELS * 4
                raw = worker.stdout.read(expected)
                if len(raw) != expected:
                    raise RuntimeError("El separador no devolvió un bloque de audio completo.")
                result = np.frombuffer(raw, dtype="<f4").reshape(WINDOW, CHANNELS)
                if not np.isfinite(result).all():
                    raise RuntimeError("El separador devolvió muestras inválidas.")
                output = result[:HOP] if tail is None else tail * (1 - fade) + result[:HOP] * fade
                tail = result[HOP:]
                try:
                    outgoing.put_nowait(np.clip(output, -1, 1))
                except Full:
                    raise RuntimeError("La salida de audio dejó de consumir los bloques a tiempo.")
                if not playback_ready.is_set() and outgoing.qsize() >= self.delay:
                    playback_ready.set()
                    self.report("status", "Filtro activo. Ajustá los instrumentos durante la reproducción.")
                window[:HOP] = window[HOP:]
                filled = HOP


class App:
    def __init__(self, root):
        self.root = root
        self.session = None
        self.messages = Queue()
        self.closing = False
        root.title("Spotify Stem Filter · Windows Beta")
        root.protocol("WM_DELETE_WINDOW", self.close)
        panel = ttk.Frame(root, padding=18)
        panel.grid(sticky="nsew")
        panel.columnconfigure(1, weight=1)
        root.columnconfigure(0, weight=1)
        for row, title in enumerate(("Cable virtual", "Salida física", "Búfer inicial")):
            ttk.Label(panel, text=title).grid(row=row, column=0, sticky="w", pady=4)
        self.source = ttk.Combobox(panel, state="readonly", width=55)
        self.destination = ttk.Combobox(panel, state="readonly", width=55)
        self.delay = ttk.Combobox(panel, state="readonly", values=("2 s", "4 s", "10 s"))
        self.controls = (self.source, self.destination, self.delay)
        for row, control in enumerate(self.controls):
            control.grid(row=row, column=1, sticky="ew", padx=(10, 0))
        self.delay.current(0)
        self.gains = []
        for row, name in enumerate(("Bajo", "Voz", "Otros", "Batería"), start=3):
            ttk.Label(panel, text=name).grid(row=row, column=0, sticky="w")
            value = tk.DoubleVar(value=1)
            self.gains.append(value)
            ttk.Scale(panel, from_=0, to=1, variable=value, command=self.update_gains).grid(
                row=row, column=1, sticky="ew", padx=(10, 0), pady=6)
        self.status = tk.StringVar()
        ttk.Label(panel, textvariable=self.status, wraplength=560).grid(
            row=7, column=0, columnspan=2, sticky="w", pady=8)
        self.refresh_button = ttk.Button(panel, text="Actualizar dispositivos", command=self.refresh)
        self.refresh_button.grid(row=8, column=0)
        self.toggle_button = ttk.Button(panel, text="Iniciar filtro", command=self.toggle)
        self.toggle_button.grid(row=8, column=1, sticky="e")
        self.refresh()
        root.after(100, self.poll)

    def refresh(self):
        devices = wasapi_devices()
        self.inputs = [(idx, dev) for idx, dev in devices
                       if dev["max_input_channels"] >= CHANNELS and is_virtual(dev)]
        self.outputs = [(idx, dev) for idx, dev in devices
                        if dev["max_output_channels"] >= CHANNELS and not is_virtual(dev)]
        for box, options in ((self.source, self.inputs), (self.destination, self.outputs)):
            previous = box.get()
            labels = [dev["name"] for _, dev in options]
            box.configure(values=labels)
            if labels:
                box.current(labels.index(previous) if previous in labels else 0)
            else:
                box.set("")
        self.toggle_button.configure(state="normal" if self.inputs and self.outputs else "disabled")
        self.status.set("Mandá Spotify o el navegador a CABLE Input en el mezclador de Windows."
                        if self.inputs else "No se detectó CABLE Output. Instalá VB-CABLE y actualizá los dispositivos.")

    def update_gains(self, _=None):
        if self.session:
            with self.session.lock:
                self.session.gains = tuple(value.get() for value in self.gains)

    def toggle(self):
        if self.session:
            self.status.set("Deteniendo…")
            self.toggle_button.configure(state="disabled")
            self.session.stop()
            return
        self.session = Session(self.inputs[self.source.current()][0],
                               self.outputs[self.destination.current()][0],
                               int(self.delay.get().split()[0]),
                               lambda key, value: self.messages.put((key, value)))
        self.update_gains()
        for control in (*self.controls, self.refresh_button):
            control.configure(state="disabled")
        self.toggle_button.configure(text="Detener")
        Thread(target=self.session.run, daemon=True).start()

    def poll(self):
        while not self.messages.empty():
            message, value = self.messages.get_nowait()
            if message == "done":
                self.session = None
                if self.closing:
                    self.root.destroy()
                    return
                for control in self.controls:
                    control.configure(state="readonly")
                self.refresh_button.configure(state="normal")
                self.toggle_button.configure(text="Iniciar filtro", state="normal")
                if not self.status.get().startswith("Error:"):
                    self.status.set("Filtro detenido.")
            else:
                self.status.set(f"Error: {value}" if message == "error" else value)
        self.root.after(100, self.poll)

    def close(self):
        self.closing = True
        if self.session:
            self.session.stop()
        else:
            self.root.destroy()


def main():
    if sys.platform != "win32":
        raise SystemExit("Esta interfaz es para Windows.")
    root = tk.Tk()
    App(root)
    root.mainloop()


if __name__ == "__main__":
    main()
