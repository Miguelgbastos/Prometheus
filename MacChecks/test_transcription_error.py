import io
import itertools
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

import transcription_error as wer


def document(*pairs):
    return {'schemaVersion': 1, 'items': [{'reference': a, 'hypothesis': b} for a, b in pairs]}


class TranscriptionErrorTests(unittest.TestCase):
    def test_individual_edit_types_and_accounting(self):
        for reference, hypothesis, expected in [('a b', 'a c', (1, 0, 0)), ('a b', 'a', (0, 1, 0)), ('a', 'a b', (0, 0, 1)), ('a b', 'a b', (0, 0, 0))]:
            with self.subTest(reference=reference, hypothesis=hypothesis):
                result = wer.evaluate(document((reference, hypothesis)), 'literal')['word']
                self.assertEqual(tuple(result[k] for k in ('substitutions', 'deletions', 'insertions')), expected)
                self.assertEqual(result['referenceUnits'], result['matches']+result['substitutions']+result['deletions'])
                self.assertEqual(result['hypothesisUnits'], result['matches']+result['substitutions']+result['insertions'])

    def test_empty_reference_is_undefined_and_insertions_are_retained(self):
        result = wer.evaluate(document(('', 'fala extra'), ('', '')), 'literal')
        self.assertIsNone(result['word']['errorRate'])
        self.assertEqual(result['word']['insertions'], 2)
        self.assertEqual(result['emptyReferenceSegments'], 2)
        mixed = wer.evaluate(document(('', 'extra'), ('fala', 'fala')), 'literal')
        self.assertEqual(mixed['word']['errorRate'], 1)

    def test_rates_can_exceed_one(self):
        self.assertEqual(wer.evaluate(document(('a', 'b c d')), 'literal')['word']['errorRate'], 3)

    def test_unicode_accents_punctuation_and_numbers_are_explicit(self):
        self.assertEqual(wer.normalize('  AÇÃO,\namanhã! ', 'speech'), 'ação amanhã')
        self.assertEqual(wer.normalize('ac\u0327a\u0303o', 'literal'), 'ação')
        self.assertNotEqual(wer.normalize('avó', 'speech'), wer.normalize('avô', 'speech'))
        self.assertNotEqual(wer.normalize('2', 'speech'), wer.normalize('dois', 'speech'))
        self.assertEqual(wer.normalize('1.000', 'speech'), '1 000')
        self.assertEqual(wer.evaluate(document(('AÇÃO!', 'ação')), 'speech')['word']['errorRate'], 0)
        self.assertEqual(wer.evaluate(document(('AÇÃO!', 'ação')), 'literal')['word']['errorRate'], 1)

    def test_cer_uses_code_points_and_includes_spaces(self):
        result = wer.evaluate(document(('a b', 'ab')), 'literal')['character']
        self.assertEqual(result['referenceUnits'], 3)
        self.assertEqual(result['deletions'], 1)
        self.assertAlmostEqual(result['errorRate'], 1/3)

    def test_aggregation_is_weighted_and_segments_do_not_cross_align(self):
        result = wer.evaluate(document(('a', 'x'), ('b c d', 'b c d')), 'literal')
        self.assertEqual(result['word']['errorRate'], .25)
        split = wer.evaluate(document(('a', ''), ('', 'a')), 'literal')
        self.assertEqual(split['word']['errors'], 2)

    def test_transposition_and_repeat_tokens(self):
        self.assertEqual(wer.edit_counts(['a', 'b'], ['b', 'a'])[0], 2)
        self.assertEqual(wer.edit_counts(['a', 'a'], ['a'])[2], 1)

    def test_exhaustive_binary_sequences_against_independent_graph_search(self):
        # Breadth-first traversal of edit graph, independent of DP recurrence.
        def oracle(left, right):
            frontier, visited = {(0, 0)}, set()
            cost = 0
            while frontier:
                closure, pending = set(frontier), list(frontier)
                while pending:
                    i, j = pending.pop()
                    if i < len(left) and j < len(right) and left[i] == right[j] and (i+1, j+1) not in closure:
                        closure.add((i+1, j+1)); pending.append((i+1, j+1))
                if (len(left), len(right)) in closure:
                    return cost
                visited |= closure
                next_states = set()
                for i, j in closure:
                    if i < len(left): next_states.add((i+1, j))
                    if j < len(right): next_states.add((i, j+1))
                    if i < len(left) and j < len(right): next_states.add((i+1, j+1))
                frontier = next_states - visited
                cost += 1
        sequences = [p for n in range(5) for p in itertools.product('ab', repeat=n)]
        for left, right in itertools.product(sequences, repeat=2):
            with self.subTest(left=left, right=right):
                counts = wer.edit_counts(left, right)
                self.assertEqual(counts[0], oracle(left, right))
                self.assertEqual(counts[0], sum(counts[1:4]))
                self.assertEqual(len(left), counts[1]+counts[2]+counts[4])
                self.assertEqual(len(right), counts[1]+counts[3]+counts[4])

    def test_invalid_schema_types_controls_and_limits(self):
        for value in [{}, {'schemaVersion': True, 'items': []}, document(), document((None, 'a')), document(('\x00', 'a')), {**document(('a', 'a')), 'extra': 1}]:
            with self.subTest(value=value), self.assertRaises(wer.EvaluationError):
                wer.evaluate(value, 'literal')
        with self.assertRaises(wer.EvaluationError): wer.normalize('x', 'unknown')
        with self.assertRaises(wer.EvaluationError): wer.normalize('x'*(wer.MAX_TEXT+1), 'speech')
        with patch.object(wer, 'MAX_CELLS', 10), self.assertRaises(wer.EvaluationError):
            wer.evaluate(document(('a b c', 'a b c')), 'literal')

    def test_budget_applies_to_total_input_before_scoring(self):
        pair = ('a', 'a')
        with patch.object(wer, 'MAX_CELLS', 10), patch.object(wer, 'edit_counts') as scorer:
            with self.assertRaises(wer.EvaluationError):
                wer.evaluate(document(pair, pair), 'literal')
            scorer.assert_not_called()
        with patch.object(wer, 'MAX_ITEMS', 1), self.assertRaises(wer.EvaluationError):
            wer.evaluate(document(pair, pair), 'literal')

    def test_all_missing_speech_is_not_success(self):
        result = wer.evaluate(document(('fala ausente', '')), 'literal')
        self.assertEqual(result['word']['errorRate'], 1)
        self.assertEqual(result['word']['deletions'], 2)
        self.assertEqual(result['character']['errorRate'], 1)

    def test_file_bounds_links_and_duplicate_keys(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)/'input.json'
            path.write_text('{"schemaVersion":1,"schemaVersion":1,"items":[]}')
            with self.assertRaises(wer.EvaluationError): wer.read_input(path)
            with patch.object(Path, 'open') as opening:
                opening.return_value.__enter__.return_value = io.BytesIO(b'x' * 20)
                with patch.object(wer, 'MAX_BYTES', 10), patch.object(Path, 'stat') as stat:
                    stat.return_value.st_size = 1
                    stat.return_value.st_mode = 0o100600
                    with self.assertRaises(wer.EvaluationError): wer.read_input(path)
            link = Path(directory)/'link.json'; link.symlink_to(path)
            with self.assertRaises(wer.EvaluationError): wer.read_input(link)
            with patch.object(wer, 'MAX_BYTES', 1), self.assertRaises(wer.EvaluationError): wer.read_input(path)

    def test_cli_aggregate_only_and_sanitized_failure(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)/'input.json'
            secret = 'conteudo-sintetico-nao-deve-aparecer'
            path.write_text(json.dumps(document((secret, secret))))
            command = [sys.executable, str(Path(wer.__file__)), str(path), '--normalization', 'literal']
            run = subprocess.run(command, capture_output=True, text=True)
            self.assertEqual(run.returncode, 0)
            self.assertNotIn(secret, run.stdout+run.stderr)
            self.assertEqual(json.loads(run.stdout)['word']['errorRate'], 0)
            path.write_text('{'+secret)
            run = subprocess.run(command, capture_output=True, text=True)
            self.assertEqual(run.returncode, 1)
            self.assertNotIn(secret, run.stdout+run.stderr)
            self.assertNotIn(str(path), run.stdout+run.stderr)


if __name__ == '__main__':
    unittest.main()
