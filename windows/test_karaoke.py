import unittest
from types import SimpleNamespace
from unittest.mock import patch

from karaoke import Chart, PlaybackClock, RATE


class KaraokeTests(unittest.TestCase):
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
