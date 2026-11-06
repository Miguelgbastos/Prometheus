from pathlib import Path
import subprocess
import sys
from types import SimpleNamespace
import unittest
from unittest.mock import patch

import check_transcription_conformance as checker


class TranscriptionConformanceTests(unittest.TestCase):
    metric = {'referenceUnits': 2, 'hypothesisUnits': 2, 'errors': 2, 'substitutions': 2,
              'deletions': 0, 'insertions': 0, 'matches': 0, 'errorRate': 1.0}

    def test_core_counts_and_rates_must_agree(self):
        self.assertTrue(checker.compare(self.metric, self.metric, True)['passed'])
        correct = {**self.metric, 'errors': 0, 'substitutions': 0, 'matches': 2, 'errorRate': 0}
        self.assertFalse(checker.compare(correct, self.metric, False)['passed'])

    def test_ambiguous_alignment_is_recorded_not_hidden(self):
        alternative = {**self.metric, 'substitutions': 0, 'deletions': 1, 'insertions': 1, 'matches': 1}
        result = checker.compare(self.metric, alternative, False)
        self.assertTrue(result['passed'])
        self.assertTrue(result['alignmentCountsDiffer'])
        self.assertFalse(checker.compare(self.metric, alternative, True)['passed'])

    def test_empty_reference_compares_counts_but_not_rate(self):
        empty = {'referenceUnits': 0, 'hypothesisUnits': 2, 'errors': 2, 'substitutions': 0,
                 'deletions': 0, 'insertions': 2, 'matches': 0, 'errorRate': None}
        self.assertEqual(checker.compare(empty, empty, True),
                         {'passed': True, 'rateCompared': False, 'alignmentCountsDiffer': False})
        with self.assertRaises(checker.ConformanceError): checker.numeric_counts({**empty, 'errorRate': 0})

    def test_invalid_types_and_impossible_counts_fail(self):
        for key, value in [('errors', True), ('errors', -1), ('errors', '2'), ('referenceUnits', 5),
                           ('hypothesisUnits', 5), ('errorRate', float('nan')), ('errorRate', float('inf')), ('errorRate', 100)]:
            with self.subTest(key=key, value=value), self.assertRaises(checker.ConformanceError):
                checker.numeric_counts({**self.metric, key: value})

    def test_external_empty_rate_convention_is_checked(self):
        class Output:
            references, hypotheses = [[]], [['a', 'b']]
            substitutions, deletions, insertions, hits = 0, 0, 2, 0
            wer, cer = 2, 2
        self.assertIsNone(checker.reference_metric(Output(), 'word')['errorRate'])
        output = Output(); output.wer = 0
        with self.assertRaises(checker.ConformanceError): checker.reference_metric(output, 'word')

    def test_wrong_package_or_python_versions_are_not_accepted(self):
        with patch.object(checker.sys, 'version_info', (3, 14)), patch.object(checker.importlib.metadata, 'version', side_effect=lambda name: checker.EXPECTED[name]):
            self.assertEqual(checker.checked_versions(), checker.EXPECTED)
        with patch.object(checker.sys, 'version_info', (3, 14)), patch.object(checker.importlib.metadata, 'version', return_value='0.0'):
            with self.assertRaises(checker.ConformanceError): checker.checked_versions()
        with patch.object(checker.sys, 'version_info', (3, 15)):
            with self.assertRaises(checker.ConformanceError): checker.checked_versions()

    def test_fixture_order_is_repeatable_and_covers_empty_and_multiple_segments(self):
        first = list(checker.fixtures())
        self.assertEqual(first, list(checker.fixtures()))
        self.assertEqual(len(first), 1179)
        self.assertEqual(len({name for name, _, _ in first}), len(first))
        self.assertTrue(any(not pairs[0][0] and pairs[0][1] for _, pairs, _ in first))
        self.assertTrue(any(len(pairs) > 1 for _, pairs, _ in first))

    def test_comparison_and_error_output_do_not_echo_reference_text(self):
        with patch.object(checker, 'checked_versions', side_effect=checker.ConformanceError('private synthetic content')):
            from contextlib import redirect_stderr, redirect_stdout
            from io import StringIO
            error, output = StringIO(), StringIO()
            with redirect_stderr(error), redirect_stdout(output): result = checker.main([])
            self.assertEqual(result, 1)
            self.assertNotIn('private synthetic content', error.getvalue()+output.getvalue())

    def test_empty_corpus_cannot_be_a_passing_run(self):
        reference = SimpleNamespace(ReduceToListOfListOfWords=lambda: None, ReduceToListOfListOfChars=lambda: None)
        with patch.object(checker, 'fixtures', return_value=iter([])), self.assertRaises(checker.ConformanceError):
            checker.run(reference, checker.EXPECTED)

    def test_cli_refuses_private_input_arguments_without_echo(self):
        secret = 'private-synthetic-argument'
        result = subprocess.run([sys.executable, str(Path(checker.__file__)), secret], capture_output=True, text=True)
        self.assertEqual(result.returncode, 1)
        self.assertNotIn(secret, result.stdout+result.stderr)
        self.assertNotIn('Traceback', result.stdout+result.stderr)


if __name__ == '__main__':
    unittest.main()
