"""Mathematical and file-contract checks for developer listening comparisons."""
import importlib.util
import json
from pathlib import Path
import struct
import tempfile
import unittest
import wave

import numpy as np

spec = importlib.util.spec_from_file_location("comparison", Path(__file__).parents[1] / "tools/compare_mic_calibration.py")
comparison = importlib.util.module_from_spec(spec)
spec.loader.exec_module(comparison)


class ComparisonTests(unittest.TestCase):
    def test_matching_is_constant_and_does_not_clip(self):
        before = .15 * np.sin(np.arange(44100) * .047)
        before[22050] = 1.7  # Constrain both files by the same achievable target.
        after = before * .125
        gains = comparison.matched_gains(before, after, 44100)
        np.testing.assert_allclose(before * gains[0], after * gains[1], atol=1e-12)
        self.assertLessEqual(max(np.max(np.abs(x * g)) for x, g in zip((before, after), gains)), 10 ** (-1 / 20) + 1e-8)
        self.assertIsNone(comparison.matched_gains(before, np.zeros_like(before), 44100))

    def test_float_wav_preserves_overrange_and_sign(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "float.wav"
            audio = np.array([0, 1.5, -2.25, 1e-10], dtype="<f4")
            comparison.float_wav(path, audio, 48000)
            contents = path.read_bytes()
            self.assertEqual(struct.unpack_from("<H", contents, 20)[0], 3)
            offset = contents.index(b"data")
            np.testing.assert_array_equal(np.frombuffer(contents[offset + 8:], dtype="<f4"), audio)

    def test_full_export_and_quiet_measurement(self):
        with tempfile.TemporaryDirectory() as folder:
            source, output, quiet = (Path(folder) / x for x in ("capture", "listening", "quiet"))
            source.mkdir()
            raw = .1 * np.sin(np.arange(48000) * .037).astype("<f4")
            residual = raw * .1
            before = .1 * np.sin(np.arange(44100) * .037).astype("<f4")
            after = before * .5
            data = {"raw": raw, "subtraction": residual, "vocalsInput": before, "vocals": after}
            names = {key: key + ".f32" for key in data}
            for key, samples in data.items():
                samples.tofile(source / names[key])
            manifest = {"schemaVersion": 1, "normalized": False, "faded": False, "frames48k": 48000,
                        "frames44k1": 44100, "publishedOutputGain": 4, "separatorDelaySamples44k1": 0, "files": names}
            (source / "comparison.json").write_text(json.dumps(manifest))
            report = comparison.compare(source, output)
            self.assertAlmostEqual(report["separatorRmsChangeDb"], -6.0206, places=4)
            self.assertAlmostEqual(report["publishedOutputGainDb"], 12.0412, places=4)
            # The removed signal is the actual difference, not loudness-matched.
            content = (output / "05_removed_by_vocals_unscaled.wav").read_bytes()
            offset = content.index(b"data")
            np.testing.assert_array_equal(np.frombuffer(content[offset + 8:], dtype="<f4"), before - after)
            for name in ("listen_A_subtraction.wav", "listen_B_vocals.wav"):
                with wave.open(str(output / name)) as wav:
                    self.assertEqual(wav.getnframes(), 44100)
            report = comparison.compare(source, quiet, quiet_only=True)
            self.assertIsNone(report["listeningGainsDb"])
            self.assertFalse((quiet / "listen_A_subtraction.wav").exists())
            for value in report["quietSubtractionEnergyReductionDb"].values():
                self.assertAlmostEqual(value, 20, places=4)
            # Reject stale/mixed exports and incomplete captures.
            with self.assertRaises(ValueError):
                comparison.compare(source, output)
            (source / names["vocals"]).write_bytes(b"\x00" * 4)
            with self.assertRaises(ValueError):
                comparison.load_capture(source)


if __name__ == "__main__":
    unittest.main()
