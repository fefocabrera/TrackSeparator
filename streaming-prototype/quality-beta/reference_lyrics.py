"""Align a user-authorized LRC reference to words observed in live audio."""
import re
import unicodedata
from difflib import SequenceMatcher
from statistics import median


STAMP = re.compile(r"\[(\d+):(\d{2}(?:\.\d+)?)\]")
TOKEN = re.compile(r"[^\W_]+", re.UNICODE)


def normalize(text):
    return TOKEN.findall("".join(c for c in unicodedata.normalize("NFKD", text.casefold())
                                 if not unicodedata.combining(c)))


class ReferenceLyrics:
    def __init__(self, text):
        self.lines = []
        self.offset = None
        self.confirmed_until = None
        self.last_published_line = None
        self.player_offset = None
        self.audio_adjustment = 0.0
        self.audio_anchors = {}
        self.line_holds = {}
        self.player_line = None
        offset_tag = re.search(r"\[offset:([+-]?\d+)\]", text, re.I)
        adjustment = int(offset_tag[1]) / 1000 if offset_tag else 0
        for line in text.splitlines():
            words = STAMP.sub("", line).strip()
            if words:
                for match in STAMP.finditer(line):
                    timestamp = int(match[1]) * 60 + float(match[2]) + adjustment
                    self.lines.append((timestamp, words))
        self.lines.sort()
        self.transition_guards = {
            timestamp: (.8 if len(normalize(self.lines[index - 1][1])) >= 7 else .45)
            for index, (timestamp, _) in enumerate(self.lines) if index
        }
        self.anchors = {}
        self.tokenized = []
        for timestamp, text in self.lines:
            tokens = normalize(text)
            if len(tokens) >= 4:
                self.tokenized.append((timestamp, tokens))
            if len(tokens) >= 3:
                self.anchors.setdefault(tuple(tokens[:3]), []).append(timestamp)

    def fuzzy_offset(self, observed):
        heard = [word for _, word in observed]
        scores = []
        for timestamp, tokens in self.tokenized:
            size = min(len(tokens), len(heard))
            if size < 4:
                continue
            target = tokens[:size]
            for i in range(len(heard) - size + 1):
                if self.offset is not None and abs(observed[i][0] - timestamp - self.offset) >= 3:
                    continue
                audio = heard[i:i + size]
                if len(set(target) & set(audio)) < 3:
                    continue
                score = SequenceMatcher(None, target, audio, autojunk=False).ratio()
                if score >= .72:
                    scores.append((score, observed[i][0] - timestamp))
        if not scores:
            return None
        best = max(score for score, _ in scores)
        offsets = [offset for score, offset in scores if score >= best - .08]
        return median(offsets) if max(offsets) - min(offsets) < 2 else None

    def line_onset(self, text, predicted, observed):
        """Refine the catalog timestamp using a nearby onset heard by Whisper."""
        tokens = normalize(text)[:4]
        if len(tokens) < 3:
            return predicted
        matches = []
        for index, (stamp, word) in enumerate(observed):
            if word != tokens[0] or abs(stamp - predicted) > 1.25:
                continue
            heard = [word for _, word in observed[index:index + len(tokens)]]
            score = SequenceMatcher(None, tokens, heard, autojunk=False).ratio()
            if score >= .75:
                matches.append((score, abs(stamp - predicted), stamp))
        return min(matches, key=lambda match: (-match[0], match[1]))[2] if matches else predicted

    def by_song_clock(self, words, start, end, song_time):
        """Use the identified recording's clock, then refine line starts locally."""
        if not self.lines:
            return [], ""
        offset = start - song_time
        if self.player_offset is None or abs(offset - self.player_offset) > 2:
            self.reset()
            self.player_offset = offset
        else:
            drift = max(-.15, min(.15, offset - self.player_offset))
            self.player_offset += drift * .3
        observed = [(stamp, token) for stamp, text in words for token in normalize(text)]
        for stamp, text in self.lines:
            expected = stamp + self.player_offset
            if stamp in self.audio_anchors or not start - 2 <= expected < end + 2:
                continue
            predicted = expected + self.audio_adjustment
            heard = self.line_onset(text, predicted, observed)
            if heard != predicted and abs(heard - expected) < 1.5:
                self.audio_anchors[stamp] = heard - expected
        if self.audio_anchors:
            recent = list(self.audio_anchors.values())[-5:]
            target = median(recent)
            self.audio_adjustment += max(-.2, min(.2, target - self.audio_adjustment))
        corrected = self.player_offset + self.audio_adjustment
        for index in range(1, len(self.lines)):
            stamp, text = self.lines[index]
            expected = self.player_line_time(stamp, corrected, guarded=False)
            if not start - 2 <= expected < end + 2 or stamp in self.audio_anchors:
                continue
            hold = self.previous_phrase_end(self.lines[index - 1][1], text, expected, observed)
            if hold is not None:
                self.line_holds[stamp] = max(hold, self.line_holds.get(stamp, hold))
        if self.player_line is None:
            for stamp, text in self.lines:
                expected = self.player_line_time(stamp, corrected)
                if expected > start:
                    break
                self.player_line = (expected, text)
        current = (self.player_line[1] if self.player_line and
                   0 <= start - self.player_line[0] <= 16 else "")
        shown = []
        for stamp, text in self.lines:
            expected = self.player_line_time(stamp, corrected)
            if not start <= expected < end:
                continue
            if self.last_published_line is not None and stamp <= self.last_published_line:
                continue
            self.last_published_line = stamp
            shown.append([expected, text])
            self.player_line = (expected, text)
        return shown, current

    def player_line_time(self, stamp, corrected, *, guarded=True):
        expected = stamp + corrected
        if stamp in self.audio_anchors:
            return max(expected, stamp + self.player_offset + self.audio_anchors[stamp])
        if guarded:
            expected += self.transition_guards.get(stamp, 0)
        return max(expected, self.line_holds.get(stamp, expected))

    @staticmethod
    def previous_phrase_end(previous, upcoming, expected, observed):
        """Keep a line visible when its distinctive ending is still audible."""
        tail = normalize(previous)[-5:]
        head = set(normalize(upcoming)[:5])
        heard = [token for _, token in observed]
        for width in range(len(tail), 1, -1):
            phrase = tail[-width:]
            if not set(phrase) - head:
                continue
            matches = [observed[i + width - 1][0] for i in range(len(heard) - width + 1)
                       if heard[i:i + width] == phrase
                       and expected <= observed[i + width - 1][0] <= expected + 2]
            if len(matches) == 1:
                return matches[0] + .2
        return None

    def correct(self, words, start, end):
        observed = [(time, word) for time, text in words for word in normalize(text)]
        candidates = []
        for i in range(len(observed) - 2):
            anchors = self.anchors.get(tuple(word for _, word in observed[i:i + 3]), ())
            if len(anchors) == 1:
                candidates.append(observed[i][0] - anchors[0])
        candidate = (median(candidates) if candidates and max(candidates) - min(candidates) <= 2
                     else self.fuzzy_offset(observed))
        if candidate is not None and (self.offset is None or abs(self.offset - candidate) < 3):
            self.offset = candidate if self.offset is None else .8 * self.offset + .2 * candidate
            self.confirmed_until = end + 12
        original = [[time, word] for time, word in words if start <= time < end]
        if self.offset is None or self.confirmed_until is None:
            return original
        if start >= self.confirmed_until:
            self.reset()
            return original
        nearby = [(time, text) for time, text in self.lines if start <= time + self.offset < end]
        if nearby:
            fresh = [(time, text) for time, text in nearby
                     if self.last_published_line is None or time > self.last_published_line]
            if not fresh:
                return original
            self.last_published_line = fresh[-1][0]
            return [[max(start, min(end - 1e-6, self.line_onset(text, time + self.offset, observed))), text]
                    for time, text in fresh]
        return original

    def reset(self):
        self.offset = None
        self.confirmed_until = None
        self.last_published_line = None
        self.player_offset = None
        self.audio_adjustment = 0.0
        self.audio_anchors.clear()
        self.line_holds.clear()
        self.player_line = None


class CatalogLyrics:
    def __init__(self, candidates):
        self.references = [ReferenceLyrics(text) for text in candidates]

    def reset(self):
        for reference in self.references:
            reference.reset()

    def by_song_clock(self, words, start, end, song_time):
        return self.references[0].by_song_clock(words, start, end, song_time)

    def correct(self, words, start, end):
        original = [[time, word] for time, word in words if start <= time < end]
        matches = [result for reference in self.references
                   if (result := reference.correct(words, start, end)) != original]
        if not matches:
            return original
        # Keep a catalog line only if the audio-supported versions agree on its wording.
        wording = {tuple(tuple(normalize(line)) for _, line in match) for match in matches}
        if len(wording) != 1:
            return original
        return min(matches, key=lambda match: abs(match[0][0] -
                   median(other[0][0] for other in matches)))
