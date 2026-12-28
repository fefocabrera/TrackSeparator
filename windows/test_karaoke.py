import unittest
from types import SimpleNamespace
from unittest.mock import patch

from karaoke import Chart, PlaybackClock, RATE


class KaraokeTests(unittest.TestCase):
    def test_song_clock_can_start_midtrack_and_reset_without_moving_audio(self):
        chart = Chart()
        chart.append({"start": 0, "end": 4, "song_time": 83.2, "chords": [], "words": [[1, "uno"]]})
        chart.append({"start": 4, "end": 8, "song_time": .2, "chords": [], "words": [[5, "dos"]]})
        self.assertEqual(chart.row_timestamp(1), "01:24  ")
        self.assertEqual(chart.row_timestamp(5), "00:01  ")
        self.assertEqual([row.start for row in chart.rows()], [0, 4])

    def test_guide_ahead_stops_at_an_analysis_gap(self):
        chart = Chart()
        for start, end in ((0, 2), (2, 4), (6, 8)):
            chart.append({"start": start, "end": end, "words": [], "chords": []})
        self.assertEqual(chart.ahead(1), 3)
        self.assertEqual(chart.ahead(5), 0)
        self.assertEqual(chart.ahead(6.5), 1.5)

    def test_catalog_lines_get_separate_rows_at_their_own_times(self):
        chart = Chart()
        chart.append({"start": 0, "end": 4, "chords": [[1, "C"], [2.5, "G"]],
                      "words": [[1, "Primera frase completa"], [2.5, "Segunda frase completa"]],
                      "lyric_lines": True})
        first, second = chart.rows()
        self.assertEqual(first.words.strip(), "Primera frase completa")
        self.assertEqual(second.words.strip(), "Segunda frase completa")
        self.assertEqual(second.start, 2.5)
        self.assertEqual(second.chords.split(), ["G"])
        self.assertTrue(chart.covers(2.5))
        self.assertFalse(chart.covers(4))

    def test_keeps_close_chords_and_next_row(self):
        chart = Chart()
        chart.append({"start": 0, "end": 4, "chords": [[1, "C"], [1.05, "G"]],
                      "words": [[1.03, "hoy"]]})
        chart.append({"start": 4, "end": 8, "chords": [[4, "Em"]],
                      "words": [[4.5, "mañana"]]})
        self.assertFalse(chart.append({"start": 2, "end": 4, "chords": [], "words": []}))
        rows = chart.rows()
        self.assertEqual(rows[0].chords.split(), ["00:00", "C", "G"])
        self.assertEqual(rows[1].chords.split(), ["00:04", "Em"])
        self.assertEqual(rows[1].words.strip(), "mañana")

    def test_playback_clock_waits_for_dac_and_freezes_in_underrun(self):
        clock = PlaybackClock()
        timing = SimpleNamespace(outputBufferDacTime=20.5, currentTime=20)
        with patch("karaoke.monotonic", return_value=10):
            clock.submit(0, RATE, timing)
        self.assertIsNone(clock.seconds(10.4))
        self.assertAlmostEqual(clock.seconds(10.75), .25)
        self.assertEqual(clock.seconds(13), 1)
        with patch("karaoke.monotonic", return_value=13):
            clock.submit(RATE, RATE, timing)
        self.assertEqual(clock.seconds(13.4), 1)
        self.assertAlmostEqual(clock.seconds(13.75), 1.25)


if __name__ == "__main__":
    unittest.main()
