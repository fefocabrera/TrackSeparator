import io
import json
import tempfile
import unittest
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from guide_metadata import CATALOG_RESPONSE_LIMIT, lrclib_record, read_catalog_response, reserve_recognition
from reference_lyrics import CatalogLyrics, ReferenceLyrics


class ReferenceTests(unittest.TestCase):
    def test_long_phrase_holds_across_an_early_catalog_boundary(self):
        reference = ReferenceLyrics("[00:01]a long phrase with a distinctive ending\n[00:03.8]next phrase begins here")
        heard = [(3.75, "a"), (4.05, "distinctive"), (4.32, "ending")]
        shown, _ = reference.by_song_clock(heard, 0, 4, 0)
        self.assertEqual([line for _, line in shown], ["a long phrase with a distinctive ending"])
        shown, current = reference.by_song_clock([], 4, 6, 4)
        self.assertEqual(current, "a long phrase with a distinctive ending")
        self.assertAlmostEqual(shown[0][0], 4.6)

    def test_shared_words_do_not_hold_the_previous_line(self):
        self.assertIsNone(ReferenceLyrics.previous_phrase_end(
            "stay with me", "stay with me tonight", 3, [(3, "with"), (3.2, "me")]))

    def test_player_clock_keeps_audio_correction_between_lines(self):
        reference = ReferenceLyrics("[00:01]one two three four\n[00:03]five six seven eight")
        heard = [(1.6, "one"), (1.7, "two"), (1.8, "three"), (1.9, "four")]
        first, _ = reference.by_song_clock(heard, 0, 2, 0)
        second, current = reference.by_song_clock([], 2, 5, 2)
        self.assertAlmostEqual(first[0][0], 1.6)
        self.assertEqual(current, "one two three four")
        self.assertAlmostEqual(second[0][0], 3.85)

    def test_later_sung_onset_is_not_pulled_into_the_previous_block(self):
        reference = ReferenceLyrics("[00:01]first line\n[00:01.8]now hear this line")
        heard = [(2.2, "now"), (2.3, "hear"), (2.4, "this"), (2.5, "line")]
        shown, _ = reference.by_song_clock(heard, 0, 2, 0)
        self.assertEqual([text for _, text in shown], ["first line"])
        shown, current = reference.by_song_clock([], 2, 4, 2)
        self.assertEqual(current, "first line")
        self.assertEqual(shown, [[2.2, "now hear this line"]])

    def test_player_clock_resets_after_a_seek(self):
        reference = ReferenceLyrics("[00:01]first line\n[00:10]later line")
        reference.by_song_clock([], 0, 2, 0)
        later, _ = reference.by_song_clock([], 2, 4, 9)
        self.assertEqual(later, [[3.45, "later line"]])

    def test_player_clock_shows_catalog_text_even_when_whisper_is_wrong(self):
        reference = CatalogLyrics(["[00:10]current line\n[00:12]next line"])
        lines, current = reference.by_song_clock([(43, "unrelated transcription")], 42, 45, 11)
        self.assertEqual(current, "current line")
        self.assertEqual(lines, [[43.45, "next line"]])

    def test_catalog_text_uses_the_onset_heard_in_the_audio(self):
        reference = ReferenceLyrics("[00:01]one two three four\n[00:05]now hear this line")
        reference.correct([(1, "one"), (1.1, "two"), (1.2, "three")], 0, 2)
        shown = reference.correct([(5.6, "now"), (5.8, "hear"), (6.0, "this"), (6.2, "time")], 4, 7)
        self.assertEqual(shown, [[5.6, "now hear this line"]])

    def test_timing_adjustment_cannot_repeat_an_already_displayed_line(self):
        reference = ReferenceLyrics("[00:01.95]one two three four\n[00:06]another line")
        words = [(1.95, "one"), (2.0, "two"), (2.1, "three")]
        self.assertEqual(reference.correct(words, 0, 2), [[1.95, "one two three four"]])
        reference.offset = .1
        self.assertEqual(reference.correct([(2.1, "garbled")], 2, 4), [[2.1, "garbled"]])
        reference.reset()
        self.assertEqual(reference.correct(words, 0, 2), [[1.95, "one two three four"]])

    def test_whisper_stays_visible_between_aligned_catalog_lines(self):
        reference = ReferenceLyrics("[00:01]one two three four\n[00:06]next line")
        reference.correct([(1, "one"), (1.1, "two"), (1.2, "three")], 0, 2)
        self.assertEqual(reference.correct([(3, "intermediate words")], 2, 4),
                         [[3, "intermediate words"]])

    def test_aligns_noisy_lyrics_and_expires_stale_alignment(self):
        reference = ReferenceLyrics(
            "[00:10.00]Mañana el cielo será claro\n"
            "[00:12.00]Otra línea para el camino"
        )
        heard = [(1, "Manana"), (1.1, "el"), (1.2, "suelo"),
                 (1.3, "sera"), (1.4, "claro")]
        self.assertEqual(reference.correct(heard, 0, 2), [[1, "Mañana el cielo será claro"]])
        self.assertEqual(reference.correct([(3, "inaudible")], 2, 4),
                         [[3, "Otra línea para el camino"]])
        self.assertEqual(reference.correct([(20, "otra canción")], 19, 21),
                         [[20, "otra canción"]])

    def test_catalog_accepts_agreement_and_rejects_conflicting_words(self):
        heard = [(1, "one"), (1.2, "two"), (1.4, "three")]
        matching = CatalogLyrics(["[00:10]one two three four", "[00:12]one two three four"])
        conflicting = CatalogLyrics(["[00:10]one two three four", "[00:12]one two three five"])
        self.assertEqual(matching.correct(heard, 0, 2), [[1, "one two three four"]])
        self.assertEqual(conflicting.correct(heard, 0, 2), [list(word) for word in heard])

    def test_unrelated_transcription_does_not_display_catalog_text(self):
        reference = ReferenceLyrics("[00:10]This line is completely different")
        self.assertEqual(reference.correct([(1, "prueba local")], 0, 2), [[1, "prueba local"]])


class MetadataTests(unittest.TestCase):
    def test_catalog_json_can_exceed_the_previous_256_kib_limit(self):
        record = {"trackName": "Demo", "artistName": "Example",
                  "syncedLyrics": "[00:04]test", "plainLyrics": "x" * (300 * 1024)}
        payload = json.dumps([record]).encode()
        self.assertEqual(read_catalog_response(io.BytesIO(payload)), [record])
        with self.assertRaises(ValueError):
            read_catalog_response(io.BytesIO(b" " * (CATALOG_RESPONSE_LIMIT + 1)))

    def test_catalog_prefers_album_and_duration_over_live_alternatives(self):
        base = {"trackName": "Demo", "artistName": "Example"}
        rows = [dict(base, albumName="Studio", duration=192, syncedLyrics="[00:01]studio"),
                dict(base, albumName="Studio", duration=180, syncedLyrics="[00:07]other edit"),
                dict(base, albumName="Live", duration=192, syncedLyrics="[00:11]live")]
        self.assertEqual(lrclib_record(rows, "Demo", "Example", album="studio", duration=192)["lrc"],
                         "[00:01]studio")

    def test_catalog_filters_other_recordings_and_deduplicates_references(self):
        record = {"trackName": "Demo", "artistName": "Example", "syncedLyrics": "[00:00]sample"}
        unrelated = dict(record, artistName="Someone else", syncedLyrics="[00:01]unrelated")
        expected = {"title": "Demo", "artist": "Example", "lrc": "[00:00]sample", "duration_match": False}
        self.assertEqual(lrclib_record([record, record, unrelated], "Demo", "Example"), expected)
        self.assertEqual(lrclib_record([unrelated], "Demo", "Example"), {})

    def test_concurrent_attempts_cannot_exceed_the_persistent_cap(self):
        with tempfile.TemporaryDirectory() as directory:
            quota = Path(directory) / "quota.sqlite3"
            with ThreadPoolExecutor(max_workers=4) as pool:
                attempts = list(pool.map(lambda _: reserve_recognition(quota, 2), range(12)))
            self.assertEqual(sum(attempts), 2)
            self.assertFalse(reserve_recognition(quota, 2))


if __name__ == "__main__":
    unittest.main()
