"""Offline tests for scripts/frame-shots.py (hq #944 T2: Duo sizes).

Needs Pillow. Run: python3 test/frame_shots_test.py
(with uv: uv run --with pillow python test/frame_shots_test.py)
"""
import importlib.util
import pathlib
import subprocess
import sys
import tempfile
import unittest

try:
    from PIL import Image
except ImportError:  # pragma: no cover
    Image = None

SCRIPT = pathlib.Path(__file__).resolve().parent.parent / "scripts" / "frame-shots.py"


def load():
    spec = importlib.util.spec_from_file_location("frame_shots", SCRIPT)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


@unittest.skipIf(Image is None, "Pillow not installed")
class FrameShotsTest(unittest.TestCase):
    def setUp(self):
        self.fs = load()
        self.tmp = tempfile.TemporaryDirectory()
        self.root = pathlib.Path(self.tmp.name)
        self.raw = self.root / "raw"
        self.raw.mkdir()
        # A closed-Duo capture (466x678 pt at 3x) and an open one (951x669 pt).
        Image.new("RGB", (1398, 2034), (200, 40, 40)).save(self.raw / "01-closed.png")
        Image.new("RGB", (2853, 2007), (40, 200, 40)).save(self.raw / "02-open.png")
        (self.root / "captions.txt").write_text(
            "01-closed|Fits the outer screen\n02-open|Both screens / side by side\n")

    def tearDown(self):
        self.tmp.cleanup()

    def run_script(self, size, out):
        return subprocess.run([sys.executable, str(SCRIPT), "--raw", str(self.raw), "--out", str(out),
                               "--captions", str(self.root / "captions.txt"), "--size", size],
                              capture_output=True, text=True)

    def test_presets_are_apples_four_sizes(self):
        self.assertEqual(self.fs.PRESETS, {
            "duo-inner": (2007, 2853), "duo-inner-wide": (2853, 2007),
            "duo-outer": (1398, 2034), "duo-outer-wide": (2034, 1398)})

    def test_parse_size(self):
        self.assertEqual(self.fs.parse_size("1320x2868"), (1320, 2868))
        self.assertEqual(self.fs.parse_size("DUO-Inner"), (2007, 2853))
        for bad in ("duo", "12x", "0x10", "axb"):
            with self.assertRaises(SystemExit):
                self.fs.parse_size(bad)

    def test_every_preset_writes_its_exact_size(self):
        for name, wh in self.fs.PRESETS.items():
            out = self.root / name
            r = self.run_script(name, out)
            self.assertEqual(r.returncode, 0, r.stderr)
            for p in ("01-closed.png", "02-open.png"):
                with Image.open(out / p) as im:
                    self.assertEqual(im.size, wh, f"{name} {p}")

    def test_wide_layout_keeps_the_whole_shot_on_the_canvas(self):
        # Wide canvas, wide shot: the shot is fitted, not bled off the edge, so
        # the right edge and the left margin show background, not the shot.
        out = self.root / "wide"
        r = self.run_script("duo-inner-wide", out)
        self.assertEqual(r.returncode, 0, r.stderr)
        with Image.open(out / "02-open.png") as im:
            W, H = im.size
            self.assertLess(im.getpixel((W - 2, H // 2))[1], 100, "right edge is background")
            self.assertGreater(im.getpixel((int(W * 0.68), H // 2))[1], 150,
                               "the shot sits right of the headline column")
            self.assertLess(im.getpixel((int(W * 0.02), H // 2))[1], 100, "left margin is background")

    def test_wide_long_caption_still_frames(self):
        (self.root / "captions.txt").write_text(
            "02-open|Supercalifragilisticexpialidocious / " + " / ".join(["line"] * 14) + "\n")
        out = self.root / "long"
        r = self.run_script("duo-outer-wide", out)
        self.assertEqual(r.returncode, 0, r.stderr)
        with Image.open(out / "02-open.png") as im:
            self.assertEqual(im.size, (2034, 1398))

    def test_wide_without_caption_centres_the_shot(self):
        (self.root / "captions.txt").write_text("")
        out = self.root / "nocap"
        r = self.run_script("duo-outer-wide", out)
        self.assertEqual(r.returncode, 0, r.stderr)
        with Image.open(out / "02-open.png") as im:
            W, H = im.size
            self.assertGreater(im.getpixel((W // 2, H // 2))[1], 150)

    def test_portrait_is_todays_layout(self):
        # Headline on top, shot below it, centred.
        out = self.root / "tall"
        r = self.run_script("1320x2868", out)
        self.assertEqual(r.returncode, 0, r.stderr)
        with Image.open(out / "01-closed.png") as im:
            self.assertEqual(im.size, (1320, 2868))
            self.assertGreater(im.getpixel((660, 1500))[0], 150)
            self.assertLess(im.getpixel((660, 60))[0], 100, "the top is the headline band")


if __name__ == "__main__":
    unittest.main()
