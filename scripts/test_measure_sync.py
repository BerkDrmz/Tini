import io
import runpy
import unittest
from pathlib import Path

measure = runpy.run_path(str(Path(__file__).with_name("measure-sync.py")))["measure"]


class RecordingTest(unittest.TestCase):
    def test_signed_bias_and_absolute_errors(self):
        data = "vocal_ms,display_ms\n100,60\n200,310\n"
        self.assertEqual(measure(io.StringIO(data), 10), (2, 25, 75, 100))

    def test_percentile_uses_nearest_rank(self):
        data = "vocal_ms,display_ms\n" + "".join(f"{i},{2*i}\n" for i in range(1, 21))
        self.assertEqual(measure(io.StringIO(data)), (20, 10.5, 10.5, 19))

    def test_bad_rows_are_rejected(self):
        for rows in ("", "1,NaN", "1,inf", "0,-2", "1,1\n1,2", "2", "2,1,0"):
            with self.subTest(rows=rows), self.assertRaises(ValueError):
                measure(io.StringIO("vocal_ms,display_ms\n" + rows))


if __name__ == "__main__":
    unittest.main()
