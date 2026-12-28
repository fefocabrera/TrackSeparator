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


def format_time(seconds):
    minutes, seconds = divmod(int(max(0, seconds)), 60)
    return f"{minutes:02d}:{seconds:02d}"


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
    catalog_line: bool = False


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
        lyric_lines = set()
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
                if item.get("lyric_lines"):
                    lyric_lines.add(time)
            previous_end = end

        current_chord = ""
        for bucket, entries in sorted(cells.items()):
            start = bucket * 4
            upper = self.row_timestamp(start)
            lower = " " * len(upper)
            spans = []
            catalog_line = False
            for stamp, (chord, word) in sorted(entries.items()):
                if not spans and len(upper) == 7 and not chord:
                    chord = current_chord
                width = max(len(chord), len(word)) + 1
                if len(upper) > 7 and (stamp in lyric_lines or len(upper) + width > 76):
                    rows.append(Row(start, stamp, upper, lower, spans, catalog_line))
                    start, spans = stamp, []
                    upper = self.row_timestamp(start) if "song_time" in (self.segment_at(start) or {}) else " " * 7
                    lower = " " * len(upper)
                    catalog_line = False
                    chord = chord or current_chord
                    width = max(len(chord), len(word)) + 1
                if word:
                    spans.append((stamp, len(lower), len(word)))
                    catalog_line |= stamp in lyric_lines
                if chord:
                    current_chord = chord
                upper += chord.ljust(width)
                lower += word.ljust(width)
            if len(upper) == 7 and current_chord:
                upper += current_chord
            rows.append(Row(start, bucket * 4 + 4, upper, lower, spans, catalog_line))
        return rows

    def segment_at(self, position):
        if position is None:
            return None
        return next((item for item in reversed(self.segments)
                     if item["start"] <= position < item["end"]), None)

    def row_timestamp(self, position):
        item = self.segment_at(position)
        if item is None or "song_time" not in item:
            return f"{format_time(position)}  "
        if item["song_time"] is None:
            return "--:--  "
        return f"{format_time(item['song_time'] + position - item['start'])}  "

    def covers(self, position):
        return any(item["start"] <= position < item["end"] for item in self.segments)

    def ahead(self, position):
        end = position
        for item in self.segments:
            if item["end"] <= position:
                continue
            if item["start"] > end + 1e-6:
                break
            end = item["end"]
        return end - position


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
        self.detected_track = None
        self.columnconfigure(0, weight=1)
        self.rowconfigure(3, weight=1)
        controls = ttk.Frame(self)
        controls.grid(row=0, column=0, columnspan=2, sticky="ew", pady=(0, 5))
        ttk.Button(controls, text="Volver al momento actual", command=self.resume).pack(side="left")
        ttk.Button(controls, text="Guías guardadas…", command=self.open).pack(side="left", padx=6)
        self.status = tk.StringVar(value="Activá la guía para seguir la canción.")
        ttk.Label(controls, textvariable=self.status, wraplength=325).pack(side="left", padx=6)
        self.track_title = tk.StringVar()
        self.track_header = ttk.Label(self, textvariable=self.track_title, font=("Segoe UI", 10, "bold"))
        self.track_header.grid(row=1, column=0, columnspan=2, sticky="w", pady=(0, 5))
        self.track_header.grid_remove()
        self.current_lyric = tk.StringVar()
        self.lyric_header = ttk.Label(self, textvariable=self.current_lyric, wraplength=500)
        self.lyric_header.grid(row=2, column=0, columnspan=2, sticky="ew", pady=(0, 5))
        self.lyric_header.grid_remove()
        self.text = tk.Text(self, height=11, width=1, font=("Consolas", 11), wrap="none",
                            background="#101012", foreground="#f1eeeb", insertbackground="#f1eeeb",
                            selectbackground="#433024", selectforeground="#f1eeeb",
                            highlightbackground="#2e2e32", highlightcolor="#d98957",
                            highlightthickness=1, borderwidth=0, padx=10, pady=8,
                            state="disabled", takefocus=True)
        scroll = ttk.Scrollbar(self, command=self.manual_scroll)
        self.text.configure(yscrollcommand=scroll.set)
        self.text.grid(row=3, column=0, sticky="nsew")
        scroll.grid(row=3, column=1, sticky="ns")
        self.text.tag_configure("current", background="#30231d")
        self.text.tag_configure("word", background="#d98957", foreground="#16110e")
        self.text.tag_configure("chord", foreground="#d98957")
        self.text.tag_configure("catalog_line", wrap="word", lmargin2=46)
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
        self.detected_track = None
        self.status.set("Analizando letra y acordes…")
        self.render()

    def append(self, event):
        if self.chart.append(event) and not self.archived:
            self.render()

    def render(self, chart=None):
        old_top = self.text.index("@0,0")
        displayed = chart or self.chart
        self.rows = displayed.rows()
        self.row_starts = [row.start for row in self.rows]
        self.text.configure(state="normal")
        self.text.delete("1.0", "end")
        for row in self.rows:
            self.text.insert("end", row.chords + "\n", ("chord",))
            self.text.insert("end", row.words + "\n", ("catalog_line",) if row.catalog_line else ())
            self.text.insert("end", "\n")
        self.text.configure(state="disabled")
        if not self.follow:
            self.text.yview(old_top)
        self.focus = None
        self.show_track(displayed.segments[-1] if displayed.segments else {})
        if not displayed.segments or self.archived:
            self.show_current_lyric({}, None)
        self.update_position(self.position)

    def show_track(self, event, position=None):
        track = " — ".join(event.get("track") or ())
        if track and event.get("song_time") is not None and position is not None:
            track += "   ·   " + format_time(event["song_time"] + position - event["start"])
        if track == self.track_title.get():
            return
        self.track_title.set(track)
        if track:
            self.track_header.grid()
        else:
            self.track_header.grid_remove()

    def update_position(self, position):
        self.position = position
        if self.archived:
            return
        if self.chart.segments:
            current = self.chart.segment_at(position)
            event = current or self.chart.segments[-1]
            self.show_track(event, position if current else None)
            self.show_current_lyric(current or {}, position)
        if self.chart.segments and not self.status.get().startswith("Guía no disponible:"):
            ahead = self.chart.ahead(position) if position is not None else 0
            details = [event.get("source", "Análisis local")]
            if self.detected_track and tuple(event.get("track") or ()) != tuple(self.detected_track):
                details.append("Detectada: " + " — ".join(self.detected_track))
            if position is not None:
                details.append(f"Adelanto {ahead:.1f} s")
            status = " · ".join(details)
            if status != self.status.get():
                self.status.set(status)
        row_id = bisect_right(self.row_starts, position) - 1 if position is not None else -1
        if row_id >= 0 and self.chart.covers(position):
            row = self.rows[row_id]
            if row.catalog_line and row.word_spans and position < row.word_spans[0][0]:
                if row_id > 0 and self.rows[row_id - 1].catalog_line:
                    row_id -= 1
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

    def show_current_lyric(self, event, position):
        line = event.get("current_line", "")
        if (line or "sincronizado con la canción" in event.get("source", "")) and position is not None:
            for timestamp, text in event["words"]:
                if timestamp <= position:
                    line = text
        if line != self.current_lyric.get():
            self.current_lyric.set(line)
            if line:
                self.lyric_header.grid()
            else:
                self.lyric_header.grid_remove()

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
