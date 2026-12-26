"""Align a user-authorized LRC reference to words observed in live audio."""
import re
import unicodedata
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
        offset_tag = re.search(r"\[offset:([+-]?\d+)\]", text, re.I)
        adjustment = int(offset_tag[1]) / 1000 if offset_tag else 0
        for line in text.splitlines():
            words = STAMP.sub("", line).strip()
            if words:
                for match in STAMP.finditer(line):
                    timestamp = int(match[1]) * 60 + float(match[2]) + adjustment
                    self.lines.append((timestamp, words))
        self.lines.sort()

    def correct(self, words, start, end):
        observed = [(time, word) for time, text in words for word in normalize(text)]
        lookup = {}
        for timestamp, text in self.lines:
            tokens = normalize(text)
            if len(tokens) >= 3:
                lookup.setdefault(tuple(tokens[:3]), []).append(timestamp)
        candidates = []
        for i in range(len(observed) - 2):
            anchors = lookup.get(tuple(word for _, word in observed[i:i + 3]), ())
            if len(anchors) == 1:
                candidates.append(observed[i][0] - anchors[0])
        if candidates:
            candidate = median(candidates)
            if max(candidates) - min(candidates) <= 2:
                if self.offset is None or abs(self.offset - candidate) < 2:
                    self.offset = candidate
        original = [[time, word] for time, word in words if start <= time < end]
        if self.offset is None or not observed:
            return original
        nearby = [(time + self.offset, text) for time, text in self.lines
                  if start <= time + self.offset < end]
        # Only replace an interval when the transcription supports the reference.
        observed_tokens = {word for _, word in observed}
        reference_tokens = {word for _, text in nearby for word in normalize(text)}
        if not nearby or len(observed_tokens & reference_tokens) < 2:
            return original
        return [[time, text] for time, text in nearby]
