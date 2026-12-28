"""Windows audio front end for the shared TrackSeparator worker."""
from contextlib import ExitStack
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
from queue import Empty, Full, Queue
import struct
import subprocess
import sys
from threading import Event, Lock, Thread
from time import monotonic
import tkinter as tk
from tkinter import filedialog, messagebox, ttk

import numpy as np
import sounddevice as sd
from live_guide import LiveGuide
from karaoke import KaraokeView, PlaybackClock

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
MODES = json.loads(WORKER.with_name("separation_modes.json").read_text("utf-8"))
HT_RUNTIME = ROOT / "htdemucs"
SIX_MODE = "htdemucs6"
SIX_MODEL = "htdemucs_6s-27M-v1.0-F16.gguf"
STEMS = ("Bajo", "Voz", "Otros", "Batería", "Guitarra", "Piano")


def wasapi_devices():
    devices = sd.query_devices()
    hosts = sd.query_hostapis()
    return [(idx, device) for idx, device in enumerate(devices)
            if "wasapi" in hosts[device["hostapi"]]["name"].lower()]


def is_virtual(device):
    name = device["name"].lower()
    return "vb-audio" in name or "cable input" in name or "cable output" in name


def enqueue_playback(queue, audio, cancelled, is_active):
    deadline = monotonic() + len(audio) / RATE + 2
    while not cancelled.is_set():
        if not is_active():
            raise RuntimeError("La salida de audio se desconectó.")
        remaining = deadline - monotonic()
        if remaining <= 0:
            raise RuntimeError("La salida de audio dejó de consumir los bloques a tiempo.")
        try:
            queue.put(audio, timeout=min(.1, remaining))
            return True
        except Full:
            continue
    return False


class Session:
    def __init__(self, source, destination, delay, report, mode, guide_language=None, reference=None,
                 catalog=False):
        self.source = source
        self.destination = destination
        self.extended = bool(guide_language and delay >= 10)
        if self.extended and not mode.get("gap") and mode["hop"] == 1:
            mode = {**mode, "window": 4, "hop": 2}
        block_seconds = mode["window"] + mode["gap"] if mode.get("gap") else mode["hop"]
        self.delay = max(1, int(np.ceil(max(delay, 8 if guide_language else 0) / block_seconds)))
        self.mode = mode
        self.report = report
        self.cancelled = Event()
        self.lock = Lock()
        self.stem_count = 6 if mode["id"] == SIX_MODE else 4
        self.gains = (1.,) * self.stem_count
        self.process = None
        self.ht_process = None
        self.blend = mode.get("blend", 0)
        self.guide_language = guide_language
        self.reference = reference
        self.catalog = catalog
        self.played_frames = 0
        self.clock = PlaybackClock()

    def stop(self):
        self.cancelled.set()
        with self.lock:
            for process in (self.process, self.ht_process):
                if process is not None and process.poll() is None:
                    process.terminate()

    def run(self):
        try:
            self.process_audio()
        except Exception as error:
            if not self.cancelled.is_set():
                self.report("error", str(error))
        finally:
            self.stop()
            for process in (self.process, self.ht_process):
                if process is not None:
                    try:
                        process.communicate(timeout=5)
                    except subprocess.TimeoutExpired:
                        process.kill()
                        process.communicate()
            self.report("done", None)

    def process_audio(self):
        window_frames = int(self.mode["window"] * RATE)
        hop_frames = int(self.mode["hop"] * RATE)
        gap_frames = round(self.mode.get("gap", 0) * RATE)
        cycle_frames = window_frames + gap_frames
        startup = getattr(subprocess, "CREATE_NO_WINDOW", 0)
        six_mode = self.mode["id"] == SIX_MODE
        if six_mode:
            executable = HT_RUNTIME / "htdemucs_sample_worker.exe"
            library = HT_RUNTIME / "stems.dll"
            model = MODELS / SIX_MODEL
            if not all(path.is_file() for path in (executable, library, model)):
                raise RuntimeError("Falta el modelo o motor de seis pistas. Instalá el paquete actualizado "
                                   "o elegí otro modo de separación.")
            self.report("status", "Cargando HTDemucs de seis pistas…")
            command = [str(executable), str(model), str(library), str(window_frames), "--six"]
            with self.lock:
                if self.cancelled.is_set():
                    return
                self.process = subprocess.Popen(command, stdin=subprocess.PIPE,
                                                stdout=subprocess.PIPE, creationflags=startup)
            worker = self.process
        else:
            if not (MODELS / "xumx_slicq_v2.onnx").is_file():
                raise RuntimeError("Falta el modelo. Extraé el ZIP completo antes de iniciar.")
            self.report("status", "Cargando el separador…")
            command = [sys.executable, "-u", str(WORKER), "--model-dir", str(MODELS),
                       "--seconds", str(self.mode["window"]), "--threads", "2", "--stream"]
            if self.mode["refine"]:
                if not (MODELS / "refined").is_dir():
                    raise RuntimeError("Faltan los pesos Open-Unmix del modo refinado.")
                command.append("--refine")
            env = dict(os.environ, OMP_NUM_THREADS="2", OPENBLAS_NUM_THREADS="1")
            with self.lock:
                if self.cancelled.is_set():
                    return
                self.process = subprocess.Popen(command, stdin=subprocess.PIPE,
                                                stdout=subprocess.PIPE, env=env,
                                                creationflags=startup)
            worker = self.process
        if self.cancelled.is_set():
            return
        if gap_frames:
            executable = HT_RUNTIME / "htdemucs_sample_worker.exe"
            library = HT_RUNTIME / "stems.dll"
            model = MODELS / "htdemucs-42M-v1.0-F16.gguf"
            if not all(path.is_file() for path in (executable, library, model)):
                raise RuntimeError("Faltan el motor o los pesos HTDemucs del paquete de Windows.")
            with self.lock:
                if self.cancelled.is_set():
                    return
                self.ht_process = subprocess.Popen(
                    [str(executable), str(model), str(library), str(window_frames)],
                    stdin=subprocess.PIPE, stdout=subprocess.PIPE, creationflags=startup)

        # Capture while the workers load, within the same bounded queue.
        incoming = Queue(maxsize=320)
        outgoing = Queue(maxsize=self.delay + 5)
        errors = Queue()
        playback_ready = Event()
        capture_caught_up = Event()
        running = False
        out_block = np.empty((0, CHANNELS), dtype=np.float32)
        out_index = 0
        capture_epoch = None

        def capture(indata, frames, timing, status):
            nonlocal capture_epoch
            if self.cancelled.is_set():
                raise sd.CallbackStop
            if capture_epoch is None:
                capture_epoch = monotonic() - max(0, timing.currentTime - timing.inputBufferAdcTime)
            try:
                if capture_caught_up.is_set() and not gap_frames and incoming.qsize() >= 80:
                    raise Full
                incoming.put_nowait(indata.copy())
            except Full:
                errors.put("El procesamiento no alcanzó el ritmo del audio. Probá el modo Fluido o desactivá la guía.")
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
                        break
                count = min(frames - written, len(out_block) - out_index)
                outdata[written:written + count] = out_block[out_index:out_index + count]
                written += count
                out_index += count
            self.clock.submit(self.played_frames, written, timing)
            self.played_frames += written

        settings = sd.WasapiSettings(auto_convert=True)

        def separate(process, audio, gains, framed=True, include_voice=False):
            frames = len(audio) | (1 << 31 if include_voice else 0)
            header = struct.pack(f"<I{len(gains)}f", frames, *gains) if framed else struct.pack("<4f", *gains)
            process.stdin.write(header)
            process.stdin.write(audio.tobytes())
            process.stdin.flush()
            expected = audio.nbytes
            raw = process.stdout.read(expected)
            if len(raw) != expected:
                raise RuntimeError("El separador no devolvió un bloque de audio completo.")
            result = np.frombuffer(raw, dtype="<f4").reshape(audio.shape)
            if not np.isfinite(result).all():
                raise RuntimeError("El separador devolvió muestras inválidas.")
            if include_voice:
                voice = np.frombuffer(process.stdout.read(len(audio) * 4), dtype="<f4")
                if len(voice) != len(audio) or not np.isfinite(voice).all():
                    raise RuntimeError("El separador no devolvió la voz completa.")
                return result, voice
            return result

        with ExitStack() as stack:
            guide = None
            guide_frame = 0
            if self.guide_language:
                try:
                    guide = LiveGuide(WORKER.with_name("guide_worker.py"), self.guide_language,
                                      self.report, extended=self.extended, reference=self.reference,
                                      catalog=self.catalog)
                except OSError as error:
                    self.report("guide_error", str(error))
                else:
                    stack.callback(guide.close)

            def separate_and_analyze(audio, gains, submit_frames):
                nonlocal guide_frame
                frame = guide_frame
                guide_frame += submit_frames
                if (guide is None or guide.cancelled.is_set() or
                        (playback_ready.is_set() and incoming.qsize() > (100 if gap_frames else 20))):
                    return separate(worker, audio, gains)
                mix, voice = separate(worker, audio, gains, include_voice=True)
                guide.submit(frame, audio[:submit_frames], voice[:submit_frames], capture_epoch)
                return mix

            parallel = stack.enter_context(ThreadPoolExecutor(max_workers=1)) if gap_frames else None
            capture_stream = stack.enter_context(sd.InputStream(
                device=self.source, samplerate=RATE, channels=CHANNELS,
                dtype="float32", blocksize=RATE // 10, callback=capture, extra_settings=settings))
            playback_stream = stack.enter_context(sd.OutputStream(
                device=self.destination, samplerate=RATE, channels=CHANNELS,
                dtype="float32", callback=playback, extra_settings=settings))
            if six_mode:
                if worker.stdout.readline().strip() != b"MODEL_READY":
                    if self.cancelled.is_set():
                        return
                    raise RuntimeError("No se pudo cargar HTDemucs de seis pistas. Probá el modo Fluido.")
            else:
                while not self.cancelled.is_set():
                    line = worker.stdout.readline()
                    if not line:
                        raise RuntimeError("El separador se cerró durante la carga. Revisá la ventana de inicio.")
                    if line.startswith(b"MODEL_READY\t"):
                        break
            if self.cancelled.is_set():
                return
            if gap_frames and self.ht_process.stdout.readline().strip() != b"MODEL_READY":
                raise RuntimeError("No se pudo cargar HTDemucs.")
            self.report("status", "Capturando audio. El modo de seis pistas usa ventanas de 7,5 s "
                        "más el tiempo de cálculo." if six_mode else
                        "Capturando cable virtual. Preparando el audio…")
            window = np.empty((cycle_frames, CHANNELS), dtype=np.float32)
            tail = None
            filled = 0
            fade = np.linspace(0, 1, hop_frames, dtype=np.float32)[:, None]
            old_weight, new_weight = np.cos(fade * (np.pi / 2)), np.sin(fade * (np.pi / 2))
            correlation = None
            hq = None
            while not self.cancelled.is_set():
                if playback_ready.is_set() and incoming.qsize() < 80:
                    capture_caught_up.set()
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
                if parallel is not None and hq is None and filled >= window_frames:
                    with self.lock:
                        gains = self.gains
                        blend = self.blend
                    hq_input = window[:window_frames]
                    hq = parallel.submit(separate, self.ht_process, hq_input, gains, False)
                    fast = separate_and_analyze(hq_input, gains, window_frames)
                if filled < cycle_frames:
                    continue
                if parallel is not None:
                    try:
                        gap = separate_and_analyze(window[window_frames:], gains, gap_frames)
                        weight = np.ones((window_frames, 1), dtype=np.float32) * blend
                        weight[:hop_frames] *= fade
                        weight[-hop_frames:] *= fade[::-1]
                        output = np.concatenate((fast * (1 - weight) + hq.result() * weight, gap))
                    except Exception:
                        if self.ht_process.poll() is None:
                            self.ht_process.terminate()
                        raise
                    hq = None
                    filled = 0
                elif six_mode:
                    # Six-source frames are delivered continuously in complete native windows;
                    # the four-source XUMX overlap branch is not involved.
                    with self.lock:
                        gains = self.gains
                    output = separate_and_analyze(window, gains, window_frames)
                    filled = 0
                else:
                    with self.lock:
                        gains = self.gains
                    result = separate_and_analyze(window, gains, hop_frames)
                    head = result[:hop_frames]
                    if tail is None:
                        output = head
                    elif hop_frames == RATE:
                        norm = np.linalg.norm(tail) * np.linalg.norm(head)
                        observed = float(np.clip(np.sum(tail * head) / norm, 0, 1)) if norm > 1e-12 else 0
                        correlation = observed if correlation is None else 0.7 * correlation + 0.3 * observed
                        power = old_weight**2 + new_weight**2 + 2 * correlation * old_weight * new_weight
                        output = (tail * old_weight + head * new_weight) / np.sqrt(power)
                    else:
                        output = tail * (1 - fade) + head * fade
                    tail = result[hop_frames:]
                    window[:hop_frames] = window[hop_frames:]
                    filled = hop_frames
                if not enqueue_playback(outgoing, np.clip(output, -1, 1), self.cancelled,
                                        lambda: playback_stream.active):
                    return
                if not playback_ready.is_set() and outgoing.qsize() >= self.delay:
                    playback_ready.set()
                    self.report("status", "Filtro activo. Ajustá los instrumentos durante la reproducción.")


def studio_theme(root):
    """Use Tk's portable theme instead of inheriting Windows' light widgets."""
    style = ttk.Style(root)
    style.theme_use("clam")
    base, panel, control, border = "#101012", "#18181b", "#222225", "#2e2e32"
    ink, muted, copper = "#f1eeeb", "#aaa6a3", "#d98957"
    root.configure(background=base)
    root.option_add("*TCombobox*Listbox.background", control)
    root.option_add("*TCombobox*Listbox.foreground", ink)
    root.option_add("*TCombobox*Listbox.selectBackground", copper)
    root.option_add("*TCombobox*Listbox.selectForeground", "#16110e")
    style.configure(".", background=panel, foreground=ink, font=("Segoe UI", 10),
                    bordercolor=border, lightcolor=border, darkcolor=border, troughcolor=control,
                    focuscolor=copper)
    style.configure("Studio.TFrame", background=base)
    style.configure("Heading.TLabel", font=("Segoe UI", 18, "bold"), background=base)
    style.configure("Subtitle.TLabel", foreground=muted, background=base)
    style.configure("Section.TLabel", font=("Segoe UI", 11, "bold"))
    style.configure("Muted.TLabel", foreground=muted)
    style.configure("TButton", background=control, padding=(10, 5))
    style.map("TButton", background=[("pressed", "#303034"), ("active", "#2e2e32")],
              foreground=[("disabled", "#777477")], bordercolor=[("focus", copper)])
    style.configure("Primary.TButton", background=copper, foreground="#16110e",
                    focuscolor="#16110e", font=("Segoe UI", 10, "bold"), padding=(15, 8))
    style.map("Primary.TButton",
              background=[("disabled", control), ("pressed", "#c37949"), ("active", "#e29c6d")],
              foreground=[("disabled", muted)], bordercolor=[("focus", ink)])
    style.configure("TCombobox", background=control, fieldbackground=control, arrowcolor=ink,
                    selectbackground=control, selectforeground=ink, padding=(6, 4))
    style.map("TCombobox", fieldbackground=[("readonly", control), ("disabled", panel)],
              foreground=[("disabled", "#817d80")], bordercolor=[("focus", copper)])
    style.configure("TCheckbutton", indicatorbackground=control)
    style.map("TCheckbutton", background=[("active", panel)],
              indicatorbackground=[("selected", copper)], foreground=[("disabled", muted)])


def section(parent, title):
    frame = ttk.Frame(parent, padding=(14, 9), relief="solid", borderwidth=1)
    ttk.Label(frame, text=title, style="Section.TLabel").grid(
        row=0, column=0, columnspan=3, sticky="w", pady=(0, 4))
    return frame


class App:
    def __init__(self, root):
        self.root = root
        self.session = None
        self.direct_stream = None
        self.routing = None
        self.routing_status = tk.StringVar(value="Preparando la salida automática…")
        self.messages = Queue()
        self.closing = False
        self.guide_enabled = False
        root.title("Live Track Separator")
        root.protocol("WM_DELETE_WINDOW", self.close)
        studio_theme(root)
        root.geometry("820x775")
        root.minsize(650, 655)
        panel = ttk.Frame(root, padding=(18, 12), style="Studio.TFrame")
        panel.grid(sticky="nsew")
        panel.columnconfigure(0, weight=1)
        panel.rowconfigure(3, weight=1)
        root.columnconfigure(0, weight=1)
        root.rowconfigure(0, weight=1)

        header = ttk.Frame(panel, style="Studio.TFrame")
        header.grid(row=0, sticky="ew", pady=(0, 10))
        header.columnconfigure(1, weight=1)
        mark = tk.Canvas(header, width=27, height=27, background="#101012", highlightthickness=0)
        for index, height in enumerate((9, 17, 23, 13)):
            left = 2 + index * 6
            mark.create_rectangle(left, 25 - height, left + 3, 25, fill="#d98957", width=0)
        mark.grid(row=0, column=0, rowspan=2, sticky="w", padx=(0, 10))
        ttk.Label(header, text="Live Track Separator", style="Heading.TLabel").grid(row=0, column=1, sticky="w")
        ttk.Label(header, text="Mezclador en vivo", style="Subtitle.TLabel").grid(row=1, column=1, sticky="w")
        self.toggle_button = ttk.Button(header, text="Iniciar filtro", command=self.toggle,
                                        style="Primary.TButton")
        self.toggle_button.grid(row=0, column=2, rowspan=2, sticky="e")

        audio = section(panel, "Audio")
        audio.grid(row=1, sticky="ew", pady=(0, 8))
        audio.columnconfigure(1, weight=1)
        self.source = ttk.Combobox(audio, state="readonly", width=28)
        self.destination = ttk.Combobox(audio, state="readonly", width=28)
        self.delay = ttk.Combobox(audio, state="readonly", values=("0 s", "1 s", "2 s", "3 s", "4 s", "8 s", "10 s"))
        self.mode = ttk.Combobox(audio, state="readonly", values=[mode["title"] for mode in MODES])
        self.controls = (self.source, self.destination, self.mode, self.delay)
        for row, (title, control) in enumerate(zip(("Cable virtual", "Salida física", "Modo", "Búfer inicial"),
                                                    self.controls), start=1):
            ttk.Label(audio, text=title).grid(row=row, column=0, sticky="w")
            control.grid(row=row, column=1, sticky="ew", padx=(14, 0), pady=1)
        self.delay.current(2)
        self.mode.current(0)
        tools = ttk.Frame(audio)
        tools.grid(row=1, column=2, rowspan=4, sticky="n", padx=(10, 0))
        self.refresh_button = ttk.Button(tools, text="Actualizar dispositivos", command=self.refresh)
        self.refresh_button.pack(fill="x")
        ttk.Button(tools, text="Cómo configurar el audio", command=self.show_audio_help).pack(fill="x")
        ttk.Button(tools, text="Mezclador de Windows",
                   command=lambda: os.startfile("ms-settings:apps-volume")).pack(fill="x")
        self.direct_enabled = tk.BooleanVar(value=True)
        self.direct_button = ttk.Checkbutton(
            audio, text="Escuchar audio directo con el filtro detenido",
            variable=self.direct_enabled, command=self.start_direct)
        self.direct_button.grid(row=5, column=0, columnspan=3, sticky="w", pady=(3, 0))

        mixer = section(panel, "Mezcla de pistas")
        mixer.grid(row=2, sticky="ew", pady=(0, 8))
        mixer.columnconfigure(1, weight=1)
        self.gains = []
        self.six_widgets = []
        for row, name in enumerate(STEMS, start=1):
            label = ttk.Label(mixer, text=name, width=12)
            label.grid(row=row, column=0, sticky="w")
            value = tk.DoubleVar(value=1)
            self.gains.append(value)
            scale, readout = self.slider(mixer, value, row)
            if row > 4:
                self.six_widgets.extend((label, scale, readout))
        self.blend = tk.DoubleVar(value=next(mode["blend"] for mode in MODES if mode.get("gap")))
        self.blend_label = ttk.Label(mixer, text="Mezcla híbrida")
        self.blend_label.grid(row=7, column=0, sticky="w")
        self.blend_control, self.blend_readout = self.slider(mixer, self.blend, 7)
        self.mode.bind("<<ComboboxSelected>>", self.update_mode)
        self.update_mode()

        guide = section(panel, "Letra y acordes")
        guide.grid(row=3, sticky="nsew")
        guide.columnconfigure(0, weight=1)
        guide.rowconfigure(1, weight=1)
        self.guide_requested = True
        self.guide_toggle = ttk.Button(guide, command=self.toggle_guide)
        self.guide_toggle.grid(row=0, column=0, sticky="w", padx=(0, 6))
        self.guide_language = ttk.Combobox(
            guide, state="readonly", values=("Automático", "Español", "English"), width=11)
        self.guide_language.grid(row=0, column=3, sticky="e", pady=(0, 4))
        self.guide_language.current(0)
        self.catalog = tk.BooleanVar(value=True)
        self.catalog_button = ttk.Checkbutton(guide, text="Consultar catálogo", variable=self.catalog)
        self.catalog_button.grid(row=0, column=1, sticky="w")
        self.reference_path = None
        self.reference_button = ttk.Button(guide, text="Elegir letra LRC", command=self.select_reference)
        self.reference_button.grid(row=0, column=2, sticky="e", padx=(0, 6))
        self.guide_view = KaraokeView(guide)
        self.guide_view.grid(row=1, column=0, columnspan=4, sticky="nsew")
        self.update_guide_controls()
        self.guide_view.status.set("Guía activa. Iniciá el filtro para analizar letra y acordes.")

        self.status = tk.StringVar()
        for row, variable in enumerate((self.status, self.routing_status), start=4):
            label = ttk.Label(panel, textvariable=variable, style="Subtitle.TLabel", wraplength=595)
            label.grid(row=row, sticky="w", pady=(4, 0))
            panel.bind("<Configure>",
                       lambda event, label=label: label.configure(wraplength=max(240, event.width - 40)),
                       add="+")
        for box in (self.source, self.destination):
            box.bind("<<ComboboxSelected>>", lambda _: self.start_direct())
        self.refresh()
        try:
            from audio_routing import AudioRouting
            self.routing = AudioRouting()
        except Exception as error:
            self.routing_status.set(f"Salida automática no disponible: {error}")
        if self.routing is not None:
            self.update_routing()
        root.after(100, self.poll)

    def slider(self, parent, value, row):
        percent = tk.StringVar(value=f"{value.get():.0%}")

        def changed(*_):
            percent.set(f"{value.get():.0%}")

        value.trace_add("write", changed)
        scale = tk.Scale(parent, variable=value, from_=0, to=1, resolution=-1,
                         orient="horizontal", showvalue=False, highlightthickness=1,
                         highlightbackground="#18181b", highlightcolor="#d98957",
                         background="#d98957", activebackground="#e29c6d",
                         troughcolor="#222225", relief="flat", sliderrelief="flat",
                         sliderlength=12, width=7, borderwidth=0, takefocus=True,
                         command=self.update_gains)
        scale.grid(row=row, column=1, sticky="ew", padx=(14, 10), pady=5)
        for key, delta in (("<Left>", -.01), ("<Right>", .01), ("<Down>", -.01), ("<Up>", .01)):
            def step(_, delta=delta):
                scale.set(max(0., min(1., value.get() + delta)))
                return "break"
            scale.bind(key, step)
        readout = ttk.Label(parent, textvariable=percent, width=5, anchor="e", style="Muted.TLabel")
        readout.grid(row=row, column=2, sticky="e")
        return scale, readout

    def update_routing(self):
        if self.closing:
            return
        if self.direct_stream is not None or self.session is not None:
            try:
                apps = self.routing.update()
            except Exception as error:
                self.routing_status.set(f"No se pudo cambiar la salida automática: {error}")
            else:
                self.routing_status.set(f"Salida automática a CABLE Input: {apps}." if apps else
                                        "Reproducí audio en Chrome o Spotify para conectarlos.")
        else:
            self.routing_status.set("Activá el audio directo o iniciá el filtro para conectar las apps.")
        self.root.after(2000, self.update_routing)

    def show_audio_help(self):
        guide = tk.Toplevel(self.root)
        guide.title("Cómo configurar el audio")
        guide.transient(self.root)
        panel = ttk.Frame(guide, padding=18)
        panel.grid()
        sections = (
            ("Después de instalar VB-CABLE",
             "En Configuración → Sistema → Sonido, comprobá que la salida predeterminada "
             "sea el dispositivo que usabas antes de instalar el controlador. Por ejemplo, "
             "Headphones (Realtek) si usás esos auriculares. Si figura CABLE Input, volvé "
             "a elegir tu salida habitual."),
            ("Para filtrar YouTube o Spotify",
             "Reproducí audio en Google Chrome o Spotify. La app asigna CABLE Input "
             "automáticamente al detectar una sesión de audio. En Chrome se aplica "
             "a todas sus pestañas. Si el cambio tarda, pausá y reanudá la reproducción.\n\n"
             "En el filtro, elegí CABLE Output en Cable virtual y Headphones (Realtek) "
             "en Salida física si usás esos auriculares. Con Audio directo activado, "
             "vas a escuchar Chrome al dejar el filtro detenido. Iniciar filtro cambia "
             "al audio procesado y Detener vuelve al audio directo."),
            ("Para volver al audio normal",
             "Al cerrar normalmente, la app restaura la salida anterior de Chrome y Spotify. "
             "Si antes apuntaban manualmente a CABLE Input, vuelven a Default. Si Windows "
             "no pudo restaurar una salida, podés elegir Default en el mezclador."),
            ("Letra y acordes",
             "Elegí Español o English antes de iniciar el filtro. Los acordes y "
             "la letra se estiman localmente mientras se reproduce la canción."),
        )
        for row, (heading, instructions) in enumerate(sections):
            ttk.Label(panel, text=heading).grid(row=2 * row, column=0, sticky="w")
            ttk.Label(panel, text=instructions, wraplength=500, justify="left").grid(
                row=2 * row + 1, column=0, sticky="w", pady=(3, 12))
        ttk.Button(panel, text="Cerrar", command=guide.destroy).grid(sticky="e")

    def refresh(self):
        devices = wasapi_devices()
        self.inputs = [(idx, dev) for idx, dev in devices
                       if dev["max_input_channels"] >= CHANNELS and is_virtual(dev)]
        self.outputs = [(idx, dev) for idx, dev in devices
                        if dev["max_output_channels"] >= CHANNELS and not is_virtual(dev)]
        default_output = next((host["default_output_device"] for host in sd.query_hostapis()
                               if "wasapi" in host["name"].lower()), -1)
        for box, options in ((self.source, self.inputs), (self.destination, self.outputs)):
            previous = box.get()
            labels = [dev["name"] for _, dev in options]
            box.configure(values=labels)
            if labels:
                preferred = next((i for i, (idx, _) in enumerate(options)
                                  if idx == default_output), 0)
                box.current(labels.index(previous) if previous in labels else preferred)
            else:
                box.set("")
        self.toggle_button.configure(state="normal" if self.inputs and self.outputs else "disabled")
        self.status.set("Mandá Spotify o el navegador a CABLE Input en el mezclador de Windows."
                        if self.inputs else "No se detectó CABLE Output. Instalá VB-CABLE y actualizá los dispositivos.")
        self.start_direct()

    def stop_direct(self):
        if self.direct_stream is not None:
            self.direct_stream.close()
            self.direct_stream = None

    def start_direct(self):
        self.stop_direct()
        source, destination = self.source.current(), self.destination.current()
        if source < 0 or destination < 0:
            return
        if not self.direct_enabled.get():
            self.status.set("Filtro detenido. Audio directo desactivado.")
            return

        def forward_audio(indata, outdata, frames, timing, status):
            outdata[:] = indata

        try:
            self.direct_stream = sd.Stream(
                device=(self.inputs[source][0], self.outputs[destination][0]),
                samplerate=RATE, channels=CHANNELS, dtype="float32",
                callback=forward_audio)
            self.direct_stream.start()
        except (sd.PortAudioError, ValueError) as error:
            self.stop_direct()
            self.status.set(f"No se pudo activar el audio directo: {error}")
        else:
            self.status.set("Audio directo activo. El filtro está detenido.")

    def update_gains(self, _=None):
        if self.session:
            with self.session.lock:
                self.session.gains = tuple(value.get() for value in self.gains[:self.session.stem_count])
                self.session.blend = self.blend.get()

    def update_mode(self, _=None):
        mode = MODES[self.mode.current()]
        for widget in self.six_widgets:
            if mode["id"] == SIX_MODE:
                widget.grid()
            else:
                widget.grid_remove()
        for widget in (self.blend_label, self.blend_control, self.blend_readout):
            if mode.get("gap"):
                widget.grid()
            else:
                widget.grid_remove()

    def update_guide_controls(self, _=None):
        stopped = self.session is None
        self.guide_toggle.configure(
            text="Desactivar guía" if self.guide_requested else "Activar guía",
            state="normal" if stopped else "disabled")
        options = stopped and self.guide_requested
        self.guide_language.configure(state="readonly" if options else "disabled")
        self.reference_button.configure(state="normal" if options else "disabled")
        self.catalog_button.configure(state="normal" if options else "disabled")
        self.delay.configure(state="readonly" if stopped else "disabled")

    def toggle_guide(self):
        self.guide_requested = not self.guide_requested
        self.update_guide_controls()
        self.guide_view.status.set("Guía activa. Iniciá el filtro para analizar letra y acordes."
                                   if self.guide_requested else "Guía desactivada.")

    def toggle(self):
        if self.session:
            self.status.set("Deteniendo…")
            self.toggle_button.configure(state="disabled")
            self.session.stop()
            return
        self.stop_direct()
        language = ("auto", "es", "en")[self.guide_language.current()] if self.guide_requested else None
        self.guide_enabled = bool(language)
        if language:
            self.guide_view.begin()
        self.session = Session(self.inputs[self.source.current()][0],
                               self.outputs[self.destination.current()][0],
                               int(self.delay.get().split()[0]),
                               lambda key, value: self.messages.put((key, value)),
                               MODES[self.mode.current()], language, self.reference_path, self.catalog.get())
        self.update_gains()
        for control in (*self.controls, self.refresh_button, self.direct_button):
            control.configure(state="disabled")
        self.toggle_button.configure(text="Detener")
        self.update_guide_controls()
        Thread(target=self.session.run, daemon=True).start()

    def select_reference(self):
        if self.reference_path:
            self.reference_path = None
            self.reference_button.configure(text="Elegir letra LRC")
            return
        path = filedialog.askopenfilename(parent=self.root, filetypes=[("Letra sincronizada", "*.lrc")])
        if path:
            self.reference_path = Path(path)
            self.reference_button.configure(text="Quitar letra LRC")

    def poll(self):
        while not self.messages.empty():
            message, value = self.messages.get_nowait()
            if message == "guide_track_detected":
                self.guide_view.detected_track = value
                if not self.guide_view.chart.segments and not self.guide_view.archived:
                    self.guide_view.show_track({"track": value})
                continue
            if message == "guide":
                self.guide_view.append(value)
                continue
            if message == "guide_error":
                self.guide_view.status.set(f"Guía no disponible: {value}")
                continue
            if message == "done":
                self.session = None
                if self.guide_enabled:
                    self.guide_view.update_position(None)
                    self.guide_view.save()
                if self.closing:
                    self.root.destroy()
                    return
                for control in self.controls:
                    control.configure(state="readonly")
                self.refresh_button.configure(state="normal")
                self.direct_button.configure(state="normal")
                self.reference_button.configure(state="normal")
                self.catalog_button.configure(state="normal")
                self.toggle_button.configure(text="Iniciar filtro", state="normal")
                self.update_guide_controls()
                filter_error = self.status.get() if self.status.get().startswith("Error:") else ""
                self.start_direct()
                if filter_error:
                    self.status.set(f"{filter_error}\n{self.status.get()}")
            else:
                self.status.set(f"Error: {value}" if message == "error" else value)
        if self.session and self.guide_enabled:
            self.guide_view.update_position(self.session.clock.seconds())
        self.root.after(100, self.poll)

    def close(self):
        if self.closing:
            return
        self.closing = True
        if self.routing is not None:
            try:
                pending = self.routing.close()
                if pending:
                    messagebox.showwarning("Salida de audio",
                                           "Restauración pendiente para " + ", ".join(pending)
                                           + ". Se reintentará al volver a abrir el filtro.",
                                           parent=self.root)
            except Exception as error:
                messagebox.showwarning("Salida de audio",
                                       f"No se pudo restaurar la salida: {error}",
                                       parent=self.root)
        self.stop_direct()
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
