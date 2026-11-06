#!/usr/bin/env python3
"""Compare synthetic WER/CER controls with a pinned, evaluation-only JiWER."""
import hashlib
import importlib.metadata
import itertools
import json
import math
from pathlib import Path
import random
import sys
import unicodedata

import transcription_error as local

EXPECTED = {'jiwer': '4.0.0', 'rapidfuzz': '3.14.3', 'click': '8.3.1'}
SEED = 20261106
EXPECTED_CASES = 1179


class ConformanceError(Exception):
    pass


def fixtures():
    # These controls have a unique alignment after either normalization policy.
    controls = [('', ''), ('', 'extra words'), ('all missing', ''), ('one two', 'one two'),
                ('one two', 'one three'), ('one two', 'one'), ('one', 'one two'),
                ('one', 'two three four'), ('AÇÃO!', 'ação'), ('avó', 'avô'),
                ('ac\u0327a\u0303o', 'ação'), ('2', 'dois'), ('a b', 'ab'),
                ('d’água às 13:30', 'd agua as 13 30'), ('🙂 café', '🙂 cafe')]
    for i, (reference, hypothesis) in enumerate(controls):
        yield f'control_{i:02}', [(reference, hypothesis)], i < 8
    # Same corpus order is stable across runs and independent from model output.
    sequences = [p for length in range(5) for p in itertools.product('ab', repeat=length)]
    for i, (left, right) in enumerate(itertools.product(sequences, repeat=2)):
        yield f'binary_{i:03}', [(' '.join(left), ' '.join(right))], False
    rng = random.Random(SEED)
    vocabulary = ('ação', 'cancelada', 'tarefa', 'não', 'sim', '2', 'dois', 'a', 'b',
                  'avó', 'avô', 'API', 'api', 'áudio', "d’água", '13:30', '1.000', '🙂')
    for i in range(200):
        pairs = [(' '.join(rng.choices(vocabulary, k=rng.randint(0, 8))),
                  ' '.join(rng.choices(vocabulary, k=rng.randint(0, 8))))
                 for _ in range(rng.randint(1, 4))]
        yield f'seeded_{i:03}', pairs, False
    # Cross-segment alignment would incorrectly cancel this deletion/insertion.
    yield 'boundary_shift', [('a', ''), ('', 'a')], True
    yield 'weighted_aggregate', [('a', 'x'), ('b c d', 'b c d')], True
    yield 'mixed_silence', [('', 'extra'), ('fala', 'fala'), ('', '')], True


def checked_versions():
    if sys.version_info[:2] != (3, 14):
        raise ConformanceError('reference_requires_python_314')
    versions = {name: importlib.metadata.version(name) for name in EXPECTED}
    if versions != EXPECTED:
        raise ConformanceError('unexpected_reference_versions')
    return versions


def numeric_counts(value):
    if not isinstance(value, dict):
        raise ConformanceError('invalid_metric')
    fields = ('referenceUnits', 'hypothesisUnits', 'errors', 'substitutions', 'deletions', 'insertions', 'matches')
    if any(type(value.get(key)) is not int or value[key] < 0 for key in fields):
        raise ConformanceError('invalid_counts')
    if value['errors'] != value['substitutions'] + value['deletions'] + value['insertions']:
        raise ConformanceError('inconsistent_errors')
    if value['referenceUnits'] != value['matches'] + value['substitutions'] + value['deletions']:
        raise ConformanceError('inconsistent_reference_length')
    if value['hypothesisUnits'] != value['matches'] + value['substitutions'] + value['insertions']:
        raise ConformanceError('inconsistent_hypothesis_length')
    rate = value.get('errorRate')
    if value['referenceUnits'] == 0:
        if rate is not None:
            raise ConformanceError('undefined_local_rate_required')
    elif type(rate) not in (int, float) or not math.isfinite(rate) or not math.isclose(rate, value['errors']/value['referenceUnits'], rel_tol=0, abs_tol=1e-12):
        raise ConformanceError('inconsistent_rate')
    return value


def reference_metric(output, unit):
    # Do not copy references, hypotheses or alignment text into the report.
    counts = {'referenceUnits': sum(len(row) for row in output.references),
              'hypothesisUnits': sum(len(row) for row in output.hypotheses),
              'errors': output.substitutions + output.deletions + output.insertions,
              'substitutions': output.substitutions, 'deletions': output.deletions,
              'insertions': output.insertions, 'matches': output.hits}
    rate = output.wer if unit == 'word' else output.cer
    if type(rate) not in (int, float) or not math.isfinite(rate) or rate < 0:
        raise ConformanceError('invalid_external_rate')
    if counts['referenceUnits'] == 0:
        # JiWER 4 documents zero for two empty strings, otherwise insertion count.
        expected = counts['insertions']
        if rate != expected:
            raise ConformanceError('unexpected_external_empty_reference_policy')
        counts['errorRate'] = None  # Compare counts, explicitly skip the rates.
    else:
        counts['errorRate'] = rate
    return numeric_counts(counts)


def compare(actual, expected, unique_alignment):
    actual, expected = numeric_counts(actual), numeric_counts(expected)
    core = all(actual[key] == expected[key] for key in ('referenceUnits', 'hypothesisUnits', 'errors'))
    rate_comparable = actual['referenceUnits'] > 0
    rate_matches = not rate_comparable or math.isclose(actual['errorRate'], expected['errorRate'], rel_tol=0, abs_tol=1e-12)
    alignment_matches = all(actual[key] == expected[key] for key in ('substitutions', 'deletions', 'insertions', 'matches'))
    return {'passed': core and rate_matches and (alignment_matches or not unique_alignment),
            'rateCompared': rate_comparable, 'alignmentCountsDiffer': not alignment_matches}


def run(reference, versions):
    differences = {'word': 0, 'character': 0}
    comparisons, rate_comparisons, undefined_rates, unique_comparisons, cases = 0, 0, 0, 0, 0
    mismatches = []
    word_transform = reference.ReduceToListOfListOfWords()
    char_transform = reference.ReduceToListOfListOfChars()
    for name, pairs, unique in fixtures():
        cases += 1
        for policy in ('literal', 'speech'):
            document = {'schemaVersion': 1, 'items': [{'reference': a, 'hypothesis': b} for a, b in pairs]}
            actual = local.evaluate(document, policy)
            # Share the explicitly specified normalization, not the distance algorithm.
            refs = [local.normalize(a, policy) for a, _ in pairs]
            hyps = [local.normalize(b, policy) for _, b in pairs]
            outputs = {'word': reference.process_words(refs, hyps, reference_transform=word_transform, hypothesis_transform=word_transform),
                       'character': reference.process_characters(refs, hyps, reference_transform=char_transform, hypothesis_transform=char_transform)}
            for unit, output in outputs.items():
                result = compare(actual[unit], reference_metric(output, unit), unique)
                comparisons += 1
                rate_comparisons += result['rateCompared']
                undefined_rates += not result['rateCompared']
                unique_comparisons += unique
                differences[unit] += result['alignmentCountsDiffer']
                if not result['passed']:
                    mismatches.append({'syntheticCase': name, 'policy': policy, 'unit': unit})
    if cases != EXPECTED_CASES or comparisons != EXPECTED_CASES * 4 or not rate_comparisons or not unique_comparisons:
        raise ConformanceError('incomplete_synthetic_comparison')
    root = Path(__file__).resolve().parent
    files = ('transcription_error.py', 'check_transcription_conformance.py', 'wer-reference-requirements.txt')
    return {'schemaVersion': 1, 'passed': not mismatches, 'syntheticCases': cases,
            'componentComparisons': comparisons, 'rateComparisons': rate_comparisons,
            'undefinedRateComparisonsSkipped': undefined_rates,
            'uniqueAlignmentComponentComparisons': unique_comparisons,
            'ambiguousAlignmentCountDifferences': differences, 'mismatches': mismatches,
            'policies': ['literal', 'speech'], 'seed': SEED, 'referenceVersions': versions,
            'pythonVersion': sys.version.split()[0], 'unicodeVersion': unicodedata.unidata_version,
            'normalizationCheckedIndependently': False,
            'zeroReferenceRatePolicy': 'project: null; JiWER 4: zero or insertion count; only counts compared',
            'sourcesSHA256': {name: hashlib.sha256((root/name).read_bytes()).hexdigest() for name in files},
            'realAudioEvaluated': False, 'transcriptContentIncluded': False}


def main(arguments=None):
    try:
        arguments = sys.argv[1:] if arguments is None else arguments
        if arguments:
            raise ConformanceError('no_input_arguments_supported')
        versions = checked_versions()
        import jiwer
        report = run(jiwer, versions)
        print(json.dumps(report, ensure_ascii=False, indent=2, allow_nan=False))
        return 0 if report['passed'] else 1
    except (ConformanceError, ImportError, OSError, ValueError):
        print('Não foi possível comparar. Prepare o ambiente de referência fixado; nenhum texto foi incluído no erro.', file=sys.stderr)
        return 1


if __name__ == '__main__':
    sys.exit(main())
