"""Stable, time-aligned rows for the Windows practice guide."""
from bisect import bisect_right
from collections import deque
from dataclasses import dataclass
import json
from pathlib import Path
from threading import Lock
from time import monotonic
import tkinter as tk
from tkinter import filedialog, ttk

RATE = 48_000


class PlaybackClock:
    def __init__(self):
        self.lock = Lock()
        self.spans = deque(maxlen=128)

    def submit(self, frame, frames, timing):
        if not frames:
            return
        start = monotonic() + max(0, timing.outputBufferDacTime - timing.currentTime)
        with self.lock:
            self.spans.append((start, frame, frames))

    def seconds(self, now=None):
        now = monotonic() if now is None else now
        with self.lock:
            for start, frame, frames in reversed(self.spans):
                if start <= now:
                    return (frame + min(frames, (now - start) * RATE)) / RATE
        return None


@dataclass
class Row:
    start: float
    end: float
    chords: str
    words: str
    word_spans: list


class Chart:
    def __init__(self):
        self.segments = []

    def append(self, event):
        if self.segments and event["start"] < self.segments[-1]["end"]:
            return False
        if event["end"] <= event["start"]:
            return False
        self.segments.append(event)
        return True

    def rows(self):
        rows = []
        cells = {}
        previous_chord = ""
        previous_end = None
        for item in self.segments:
            start, end = item["start"], item["end"]
            if previous_end is not None and start > previous_end:
                previous_chord = ""
            for stamp in range(int(start // 4), int((end - 1e-8) // 4) + 1):
                cells.setdefault(stamp, {})
            for time, chord in item["chords"]:
                if chord != previous_chord:
                    cells[int(time // 4)].setdefault(time, ["", ""])[0] = chord
                    previous_chord = chord
            for time, word in item["words"]:
                slot = cells[int(time // 4)].setdefault(time, ["", ""])
                slot[1] = " ".join(filter(None, (slot[1], word)))
            previous_end = end

        current_chord = ""
        for bucket, entries in sorted(cells.items()):
            start = bucket * 4
            upper = f"{start // 60:02d}:{start % 60:02d}  "
            lower = " " * len(upper)
            spans = []
            for stamp, (chord, word) in sorted(entries.items()):
                if not spans and len(upper) == 7 and not chord:
                    chord = current_chord
                width = max(len(chord), len(word)) + 1
                if len(upper) + width > 76 and len(upper) > 7:
                    rows.append(Row(start, stamp, upper, lower, spans))
                    start, upper, lower, spans = stamp, " " * 7, " " * 7, []
                    chord = chord or current_chord
                    width = max(len(chord), len(word)) + 1
                if word:
                    spans.append((stamp, len(lower), len(word)))
                if chord:
                    current_chord = chord
                upper += chord.ljust(width)
                lower += word.ljust(width)
            if len(upper) == 7 and current_chord:
                upper += current_chord
            rows.append(Row(start, bucket * 4 + 4, upper, lower, spans))
        return rows

    def covers(self, position):
        return any(item["start"] <= position < item["end"] for item in self.segments)


class KaraokeView(ttk.Frame):
    def __init__(self, parent):
        super().__init__(parent)
        self.chart = Chart()
        self.rows = []
        self.row_starts = []
        self.follow = True
        self.archived = False
        self.focus = None
        self.position = None
        self.columnconfigure(0, weight=1)
        self.rowconfigure(1, weight=1)
        controls = ttk.Frame(self)
        controls.grid(row=0, column=0, columnspan=2, sticky="ew", pady=(0, 5))
        ttk.Button(controls, text="Volver al momento actual", command=self.resume).pack(side="left")
        ttk.Button(controls, text="Guías guardadas…", command=self.open).pack(side="left", padx=6)
        self.status = tk.StringVar(value="Activá la guía para seguir la canción.")
        ttk.Label(controls, textvariable=self.status, wraplength=325).pack(side="left", padx=6)
        self.text = tk.Text(self, height=4, width=1, font=("Consolas", 11), wrap="none",
                            background="#101012", foreground="#f1eeeb", insertbackground="#f1eeeb",
                            selectbackground="#433024", selectforeground="#f1eeeb",
                            highlightbackground="#2e2e32", highlightcolor="#d98957",
                            highlightthickness=1, borderwidth=0, padx=10, pady=8,
                            state="disabled", takefocus=True)
        scroll = ttk.Scrollbar(self, command=self.manual_scroll)
        self.text.configure(yscrollcommand=scroll.set)
        self.text.grid(row=1, column=0, sticky="nsew")
        scroll.grid(row=1, column=1, sticky="ns")
        self.text.tag_configure("current", background="#30231d")
        self.text.tag_configure("word", background="#d98957", foreground="#16110e")
        self.text.tag_configure("chord", foreground="#d98957")
        for event in ("<MouseWheel>", "<Button-4>", "<Button-5>", "<Prior>", "<Next>", "<Up>", "<Down>"):
            self.text.bind(event, self.pause_follow, add="+")

    @property
    def folder(self):
        return Path.home() / "Documents" / "TrackSeparator" / "Guías"

    def pause_follow(self, _=None):
        self.follow = False

    def manual_scroll(self, *args):
        self.pause_follow()
        self.text.yview(*args)

    def begin(self):
        self.chart = Chart()
        self.archived = False
        self.follow = True
        self.position = None
        self.status.set("Analizando letra y acordes…")
        self.render()

    def append(self, event):
        if self.chart.append(event) and not self.archived:
            self.status.set("")
            self.render()

    def render(self, chart=None):
        old_top = self.text.index("@0,0")
        self.rows = (chart or self.chart).rows()
        self.row_starts = [row.start for row in self.rows]
        self.text.configure(state="normal")
        self.text.delete("1.0", "end")
        for row in self.rows:
            self.text.insert("end", row.chords + "\n", ("chord",))
            self.text.insert("end", row.words + "\n\n")
        self.text.configure(state="disabled")
        if not self.follow:
            self.text.yview(old_top)
        self.focus = None
        self.update_position(self.position)

    def update_position(self, position):
        self.position = position
        if self.archived:
            return
        row_id = bisect_right(self.row_starts, position) - 1 if position is not None else -1
        if row_id >= 0 and self.chart.covers(position):
            row = self.rows[row_id]
            word = next(((column, size) for stamp, column, size in reversed(row.word_spans)
                         if stamp <= position), None)
            focus = (row_id, word)
        else:
            focus = None
        if focus == self.focus:
            return
        self.text.tag_remove("current", "1.0", "end")
        self.text.tag_remove("word", "1.0", "end")
        previous, self.focus = self.focus, focus
        if focus is None:
            return
        line = 3 * row_id + 1
        self.text.tag_add("current", f"{line}.0", f"{line + 2}.0")
        if word is not None:
            column, size = word
            self.text.tag_add("word", f"{line + 1}.{column}", f"{line + 1}.{column + size}")
        if self.follow and (previous is None or previous[0] != row_id):
            self.text.yview(f"{max(1, line - 3)}.0")

    def resume(self):
        self.follow = True
        if self.archived:
            self.archived = False
            self.render()
        else:
            self.focus = None
            self.update_position(self.position)

    def save(self):
        if not self.chart.segments:
            return
        from datetime import datetime

        try:
            self.folder.mkdir(parents=True, exist_ok=True)
            path = self.folder / f"Guía {datetime.now():%Y-%m-%d %H-%M-%S-%f}.json"
            temp = path.with_suffix(".tmp")
            temp.write_text(json.dumps(self.chart.segments, ensure_ascii=False), encoding="utf-8")
            temp.replace(path)
            self.status.set("Guía guardada")
        except OSError as error:
            self.status.set(f"No se pudo guardar: {error}")

    def open(self):
        path = filedialog.askopenfilename(parent=self, initialdir=self.folder,
                                          filetypes=[("Guías TrackSeparator", "*.json")])
        if not path:
            return
        try:
            chart = Chart()
            for event in json.loads(Path(path).read_text(encoding="utf-8")):
                chart.append(event)
            self.archived = True
            self.follow = False
            self.render(chart)
            self.text.yview("1.0")
            self.status.set(Path(path).stem)
        except (OSError, ValueError, TypeError, KeyError) as error:
            self.status.set(f"No se pudo abrir: {error}")
