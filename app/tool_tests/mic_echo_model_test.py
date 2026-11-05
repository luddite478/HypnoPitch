"""Numerical and data-isolation checks for the frozen full-band experiment."""
from pathlib import Path
import json
import os
import sys
import unittest

import numpy as np
sys.path.insert(0, str(Path(__file__).parents[1] / "tools"))
from fit_mic_echo_model import FIRDesign, fit_fir, interval_score, predict, read_capture, select_model, shifted_reference


class FrozenEchoTests(unittest.TestCase):
    def test_convolution_and_adjoint_match_explicit_matrix(self):
        rng = np.random.default_rng(3)
        reference = rng.normal(size=500)
        begin, end, taps = 43, 311, 19
        design = FIRDesign(reference, begin, end, taps)
        matrix = reference[np.arange(begin, end)[:, None] - np.arange(taps)]
        coefficients, residual = rng.normal(size=taps), rng.normal(size=end - begin)
        np.testing.assert_allclose(design.forward(coefficients), matrix @ coefficients, atol=1e-12)
        np.testing.assert_allclose(design.adjoint(residual), matrix.T @ residual, atol=1e-12)
        self.assertAlmostEqual(np.dot(design.forward(coefficients), residual),
                               np.dot(coefficients, design.adjoint(residual)), places=10)
        target = rng.normal(size=len(reference))
        ridge = .01
        fitted, solver = fit_fir(reference, target, begin, end, taps, ridge)
        scale = np.sqrt(np.mean(reference[begin:end] ** 2))
        expected = np.linalg.solve(matrix.T @ matrix + ridge * len(residual) * scale ** 2 * np.eye(taps),
                                   matrix.T @ target[begin:end])
        self.assertTrue(solver["converged"])
        np.testing.assert_allclose(fitted, expected, rtol=2e-4, atol=1e-6)

    def test_quiet_only_fit_preserves_correlated_new_voice_and_tail(self):
        rng = np.random.default_rng(7)
        quiet_begin, quiet_end, total = 1000, 49000, 97000
        reference = rng.normal(scale=.1, size=total)
        h = np.zeros(33)
        h[0], h[7], h[32] = .4, -.12, .07
        echo = predict(shifted_reference(reference, 17), h)
        voice = np.zeros(total)
        t = np.arange(total - quiet_end)
        voice[quiet_end:] = .1 * np.sin(2 * np.pi * 220 * t / 48000) * np.exp(-5 * t / len(t)) + .1 * reference[quiet_end:]
        mic = echo + voice
        options = dict(taps_choices=(16, 128), ridges=(1e-8, 1e-4), max_iterations=100)
        coefficients, delay, report = select_model(reference, mic, quiet_begin, quiet_end, **options)
        # A loud, different second-loop performance cannot alter fitted delay,
        # coefficients or selection. This guards against double-talk target leaks.
        altered = mic.copy()
        altered[quiet_end:] = rng.normal(scale=20, size=total - quiet_end)
        altered_reference = reference.copy()
        altered_reference[quiet_end:] = rng.normal(scale=20, size=total - quiet_end)
        again, next_delay, next_report = select_model(altered_reference, altered, quiet_begin, quiet_end, **options)
        np.testing.assert_array_equal(coefficients, again)
        self.assertEqual(delay, next_delay)
        self.assertEqual(report["selected"]["taps"], 128)
        self.assertEqual(report["selected"]["ridge"], next_report["selected"]["ridge"])
        cleaned = mic - predict(shifted_reference(reference, delay), coefficients)
        np.testing.assert_allclose(cleaned[quiet_end:], voice[quiet_end:], atol=2e-6)
        self.assertFalse(report["selectionUsesSecondLoopMic"])
        self.assertFalse(report["refitAfterSelection"])

    def test_shift_convention_and_invalid_history(self):
        np.testing.assert_array_equal(shifted_reference(np.arange(6), 2), [0, 0, 0, 1, 2, 3])
        np.testing.assert_array_equal(shifted_reference(np.arange(6), -2), [2, 3, 4, 5, 0, 0])
        with self.assertRaises(ValueError):
            FIRDesign(np.zeros(100), 2, 50, 10)
        with self.assertRaises(ValueError):
            fit_fir(np.zeros(100), np.ones(100), 20, 80, 10, .01)

    @unittest.skipUnless(os.environ.get("HP_ECHO_REFERENCE_ARCHIVE"), "Optional local recorded-reference fixture")
    def test_actual_reference_linear_sanity(self):
        _, _, reference, quiet_begin, voice_begin, voice_end = read_capture(Path(os.environ["HP_ECHO_REFERENCE_ARCHIVE"]))
        h = np.zeros(2048)
        h[0], h[83], h[751], h[1701] = .18, -.09, .04, .02
        # Use real playback excitation but an independently known synthetic mic.
        # No actual captured second-loop microphone data enters this check.
        synthetic = predict(shifted_reference(reference, 1725), h)
        synthetic += np.random.default_rng(17).normal(scale=1e-5, size=len(reference))
        coefficients, delay, selection = select_model(reference, synthetic, quiet_begin, voice_begin)
        prediction = predict(shifted_reference(reference, delay), coefficients)
        held_out = interval_score(synthetic, prediction, voice_begin, voice_end)
        self.assertGreater(held_out["energyReductionDb"], 20)
        print(json.dumps({"syntheticKnownEchoActualPlaybackReference": True,
            "selectedTaps": selection["selected"]["taps"], "selectedRidge": selection["selected"]["ridge"],
            "quietValidationReductionDb": selection["selected"]["validation"]["energyReductionDb"],
            "secondLoopReductionDb": held_out["energyReductionDb"]}), flush=True)


if __name__ == "__main__":
    unittest.main()
