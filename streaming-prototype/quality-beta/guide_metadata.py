"""Optional metadata-only lookup against a configured, licensed lyric catalog."""
import asyncio
from contextlib import closing
from datetime import datetime, timezone
import io
import json
import os
from pathlib import Path
import sqlite3
import subprocess
import sys
from threading import Event, Thread
from time import monotonic
from urllib.parse import urlencode, urlsplit
from urllib.request import Request, urlopen
from uuid import uuid4
import wave

from reference_lyrics import CatalogLyrics, ReferenceLyrics, normalize

CATALOG_RESPONSE_LIMIT = 2 * 1024 * 1024


def read_catalog_response(response):
    payload = response.read(CATALOG_RESPONSE_LIMIT + 1)
    if len(payload) > CATALOG_RESPONSE_LIMIT:
        raise ValueError("La respuesta del catálogo supera el límite.")
    return json.loads(payload)


async def windows_track():
    from winrt.windows.media.control import GlobalSystemMediaTransportControlsSessionManager as Manager
    manager = await Manager.request_async()
    candidates = []
    for session in manager.get_sessions():
        source = session.source_app_user_model_id.lower()
        if "spotify" in source or "chrome" in source:
            playback = session.get_playback_info()
            if playback and int(playback.playback_status) == 4:
                candidates.append(session)
    # When multiple sources play, the captured mix cannot be attributed reliably.
    if len(candidates) != 1:
        return None
    info = await candidates[0].try_get_media_properties_async()
    if info and info.title.strip() and info.artist.strip():
        timeline = candidates[0].get_timeline_properties()
        duration = (timeline.end_time - timeline.start_time).total_seconds() if timeline else 0
        clock = None
        if timeline and duration > 0:
            updated = timeline.last_updated_time
            if updated.tzinfo is None:
                updated = updated.replace(tzinfo=timezone.utc)
            age = (datetime.now(timezone.utc) - updated).total_seconds()
            position = (timeline.position - timeline.start_time).total_seconds()
            if 0 <= age <= duration and 0 <= position <= duration:
                clock = (monotonic() - age - position, duration)
        return info.title.strip(), info.artist.strip(), info.album_title.strip(), duration, clock
    return None


def desktop_track():
    if sys.platform == "win32":
        return asyncio.run(asyncio.wait_for(windows_track(), timeout=4))
    if sys.platform == "darwin":
        result = subprocess.run(
            ["/usr/bin/osascript", "-e", '''
if application "Spotify" is running then
    tell application "Spotify"
        if player state is playing then
            return (name of current track) & linefeed & (artist of current track) & linefeed & (album of current track) & linefeed & ((duration of current track) as text) & linefeed & (player position as text)
        end if
    end tell
end if
'''], capture_output=True, text=True, timeout=5)
        lines = result.stdout.strip().splitlines()
        if result.returncode == 0 and len(lines) == 5 and all(lines[:2]):
            title, artist, album, duration, position = lines
            try:
                duration = float(duration.replace(",", ".")) / 1000
                position = float(position.replace(",", "."))
                clock = (monotonic() - position, duration) if 0 <= position <= duration else None
                return title, artist, album, duration, clock
            except ValueError:
                return title, artist
    return None


def reserve_recognition(path, limit):
    """Commit one reservation before making a request, even if it fails."""
    period = "total"
    with closing(sqlite3.connect(path, timeout=2)) as db, db:
        db.execute("CREATE TABLE IF NOT EXISTS quotas (period TEXT PRIMARY KEY, used INTEGER NOT NULL)")
        db.execute("BEGIN IMMEDIATE")
        row = db.execute("SELECT used FROM quotas WHERE period = ?", (period,)).fetchone()
        if row and row[0] >= limit:
            return False
        db.execute("INSERT INTO quotas VALUES (?, 1) ON CONFLICT(period) DO UPDATE SET used = used + 1",
                   (period,))
    return True


def recognize_audd(samples, token):
    with io.BytesIO() as buffer:
        with wave.open(buffer, "wb") as audio:
            audio.setnchannels(1)
            audio.setsampwidth(2)
            audio.setframerate(16000)
            audio.writeframes(samples)
        clip = buffer.getvalue()
    boundary = uuid4().hex
    body = (f'--{boundary}\r\nContent-Disposition: form-data; name="api_token"\r\n\r\n{token}\r\n'
            f'--{boundary}\r\nContent-Disposition: form-data; name="file"; filename="sample.wav"\r\n'
            'Content-Type: audio/wav\r\n\r\n').encode() + clip + f"\r\n--{boundary}--\r\n".encode()
    request = Request("https://api.audd.io/", data=body,
                      headers={"Content-Type": f"multipart/form-data; boundary={boundary}"})
    with urlopen(request, timeout=12) as response:
        result = json.loads(response.read(128 * 1024))
    result = result.get("result") if isinstance(result, dict) else None
    if isinstance(result, dict) and result.get("title") and result.get("artist"):
        return result["title"], result["artist"]
    return None


class MetadataLookup:
    def __init__(self, endpoint, on_track=None):
        parsed = urlsplit(endpoint)
        if parsed.scheme != "https" or not parsed.netloc or parsed.query or parsed.fragment:
            raise ValueError("El catálogo de letras debe usar una URL HTTPS sin parámetros.")
        self.endpoint = endpoint
        self.on_track = on_track
        self.reference = None
        self.reference_track = None
        self.reference_has_duration = False
        self.track = None
        self.clock = None
        self.stop = Event()
        self.missing_track = False
        self.sample = None
        self.retry_after = 0
        self.audd_key = os.environ.get("TRACKSEPARATOR_AUDD_TOKEN") if sys.platform == "win32" else None
        self.audd_limit = max(0, min(300, int(os.environ.get("TRACKSEPARATOR_AUDD_REQUEST_LIMIT", "0"))))
        self.shazam = os.environ.get("TRACKSEPARATOR_SHAZAM_RESULT")
        Thread(target=self.run, name="lyric-catalog", daemon=True).start()

    def submit_sample(self, samples):
        if self.audd_key and self.audd_limit and self.missing_track and monotonic() >= self.retry_after:
            self.retry_after = monotonic() + 90
            self.sample = samples

    def run(self):
        previous = None
        retry_at = 0
        recognition = None
        recognition_until = 0
        while not self.stop.is_set():
            try:
                metadata = desktop_track()
                track = metadata[:2] if metadata else None
                album, duration = metadata[2:4] if metadata and len(metadata) >= 4 else ("", 0)
                self.clock = (track, *metadata[4]) if metadata and len(metadata) > 4 and metadata[4] else None
                self.missing_track = track is None
                if self.shazam:
                    flag = Path(self.shazam + ".needed")
                    if track is None:
                        flag.touch()
                        try:
                            match = json.loads(Path(self.shazam).read_text("utf-8"))
                            age = datetime.now(timezone.utc).timestamp() - match["time"]
                            if 0 <= age < 45:
                                track = (match["title"], match["artist"])
                        except (OSError, ValueError, KeyError, TypeError):
                            pass
                    else:
                        flag.unlink(missing_ok=True)
                if track is not None:
                    recognition = None
                    self.sample = None
                if track is None and self.sample is not None:
                    sample, self.sample = self.sample, None
                    config = Path(os.environ["LOCALAPPDATA"]) / "TrackSeparator"
                    config.mkdir(exist_ok=True)
                    if reserve_recognition(config / "audd-quota.sqlite3", self.audd_limit):
                        recognition = recognize_audd(sample, self.audd_key)
                        recognition_until = monotonic() + 45
                if track is None and monotonic() < recognition_until:
                    track = recognition
                key = (track, album, duration) if track else None
                if track != self.track:
                    self.track = track
                    if self.on_track:
                        self.on_track(track)
                if key != previous:
                    self.reference = None
                    self.reference_has_duration = False
                    previous = key
                    retry_at = 0
                if track and retry_at != float("inf") and monotonic() >= retry_at:
                    retry_at = monotonic() + 12
                    try:
                        lrclib = self.endpoint == "https://lrclib.net/api/search"
                        keys = ("track_name", "artist_name") if lrclib else ("title", "artist")
                        query = urlencode(dict(zip(keys, track)))
                        request = Request(f"{self.endpoint}?{query}", headers={
                            "User-Agent": "TrackSeparator (https://github.com/fefocabrera/TrackSeparator)"})
                        with urlopen(request, timeout=5) as response:
                            body = read_catalog_response(response)
                        if lrclib:
                            body = lrclib_record(body, *track, album=album, duration=duration)
                        exact = isinstance(body, dict) and all(
                                    str(value).casefold() == str(body.get(key, "")).casefold()
                                    for key, value in zip(("title", "artist"), track))
                        if exact and body.get("candidates"):
                            self.reference = CatalogLyrics(body["candidates"])
                        elif exact and isinstance(body.get("lrc"), str):
                            self.reference = ReferenceLyrics(body["lrc"])
                        if self.reference:
                            self.reference_track = track
                            self.reference_has_duration = body.get("duration_match", False)
                        retry_at = float("inf")
                    except (OSError, ValueError):
                        pass  # The player still identified the song if the catalog is offline.
            except (OSError, ValueError, ImportError, RuntimeError, sqlite3.Error):
                self.reference = None
                self.track = None
                self.clock = None
                previous = None
            self.stop.wait(2)


def lrclib_record(matches, title, artist, *, album="", duration=0):
    if not isinstance(matches, list):
        return {}
    exact = [item for item in matches if isinstance(item, dict)
              and str(item.get("trackName", "")).casefold() == title.casefold()
              and str(item.get("artistName", "")).casefold() == artist.casefold()
              and isinstance(item.get("syncedLyrics"), str) and item["syncedLyrics"].strip()]
    if duration > 0:
        timed = [item for item in exact if isinstance(item.get("duration"), (int, float))
                 and abs(item["duration"] - duration) <= 2]
        if timed:
            exact = timed
    else:
        timed = []
    if album:
        album_matches = [item for item in exact
                         if str(item.get("albumName", "")).strip().casefold() == album.casefold()]
        if album_matches:
            exact = album_matches
    album_tokens = set(normalize(album))
    exact.sort(key=lambda item: (
        -len(album_tokens & set(normalize(str(item.get("albumName") or "")))),
        abs(item["duration"] - duration) if isinstance(item.get("duration"), (float, int)) else float("inf")))
    lyrics = list(dict.fromkeys(item["syncedLyrics"] for item in exact))
    if len(lyrics) == 1:
        return {"title": title, "artist": artist, "lrc": lyrics[0], "duration_match": bool(timed)}
    if lyrics:
        return {"title": title, "artist": artist, "candidates": lyrics[:12], "duration_match": bool(timed)}
    return {}
