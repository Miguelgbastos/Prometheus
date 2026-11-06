import importlib.util
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location("der_conformance", Path(__file__).with_name("check-der-conformance.py"))
der = importlib.util.module_from_spec(spec)
spec.loader.exec_module(der)


class ReferenceConformanceSafetyTests(unittest.TestCase):
    summary = """*** Performance analysis for Speaker Diarization for ALL ***
SCORED SPEAKER TIME =10.000000 secs
MISSED SPEAKER TIME =0.000000 secs
FALARM SPEAKER TIME =0.000000 secs
SPEAKER ERROR TIME =5.000000 secs
"""

    def test_components_match_while_rounded_display_rate_is_not_used(self):
        expected = der.parse_reference(self.summary)
        self.assertTrue(der.compare_components({**expected, "diarizationErrorRate": 0.5}, expected))
        self.assertFalse(der.compare_components({**expected, "confusionSpeakerSeconds": 0, "diarizationErrorRate": 0}, expected))
        self.assertFalse(der.compare_components({**expected, "diarizationErrorRate": 50}, expected))

    def test_incomplete_or_ambiguous_reference_is_rejected(self):
        for output in ["", self.summary.replace("FALARM SPEAKER TIME", "OTHER"), self.summary * 2,
                       self.summary + "SPEAKER ERROR TIME =0.000000 secs\n"]:
            with self.subTest(output_length=len(output)), self.assertRaises(der.ConformanceError):
                der.parse_reference(output)

    def test_invalid_values_cannot_be_passing_scores(self):
        for value in ["nan", "inf", "-1"]:
            with self.subTest(value=value), self.assertRaises(der.ConformanceError):
                der.parse_reference(self.summary.replace("10.000000", value))
        expected = der.parse_reference(self.summary)
        for value in [True, "10", float("nan"), float("inf"), None]:
            with self.subTest(value=value), self.assertRaises(der.ConformanceError):
                der.compare_components({**expected, "referenceSpeakerSeconds": value}, expected)

    def test_reference_must_be_exact_pinned_bytes_and_not_a_symlink(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "reference.pl"
            with self.assertRaises(der.ConformanceError):
                der.checked_reference(path)
            path.write_bytes(b"not the pinned source")
            with self.assertRaises(der.ConformanceError):
                der.checked_reference(path)
            link = Path(directory) / "link.pl"
            link.symlink_to(path)
            with self.assertRaises(der.ConformanceError):
                der.checked_reference(link)

    def test_explicit_fetch_does_not_overwrite_unknown_local_file(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "reference.pl"
            path.write_bytes(b"preserve this file")
            with patch.object(der, "REFERENCE", path), patch.object(der.urllib.request, "urlopen") as network:
                with self.assertRaises(der.ConformanceError):
                    der.fetch_reference()
                network.assert_not_called()
            self.assertEqual(path.read_bytes(), b"preserve this file")

    def test_fixtures_are_reproducible_with_explicit_empty_reference_limits(self):
        cases = list(der.fixtures())
        self.assertEqual(cases, list(der.fixtures()))
        self.assertEqual(len(cases), 216)
        self.assertEqual(len({name for name, _ in cases}), 216)
        self.assertEqual([name for name, data in cases if not data["reference"]], ["empty_reference", "silence"])
        for _, data in cases:
            for item in data["reference"] + data["predicted"]:
                self.assertLess(item["start"], item["end"])
                self.assertLessEqual(item["end"], data["durationSeconds"])


if __name__ == "__main__":
    unittest.main()
