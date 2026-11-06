#!/usr/bin/env python3
"""Offline, aggregate WER/CER evaluation. Never emits transcript content."""
import argparse
import json
from pathlib import Path
import sys
import unicodedata

MAX_BYTES = 4 * 1024 * 1024
MAX_ITEMS = 2000
MAX_TEXT = 20_000
MAX_CELLS = 5_000_000


class EvaluationError(Exception):
    pass


def normalize(text, policy):
    if policy not in ('literal', 'speech') or not isinstance(text, str) or len(text) > MAX_TEXT:
        raise EvaluationError('invalid_text_or_policy')
    # Reject controls except whitespace; do not silently remove hidden content.
    if any(unicodedata.category(c).startswith('C') and not c.isspace() for c in text):
        raise EvaluationError('unsupported_control')
    value = unicodedata.normalize('NFC', text)
    if policy == 'speech':
        value = unicodedata.normalize('NFC', value.casefold())
        value = ''.join(' ' if unicodedata.category(c).startswith('P') else c for c in value)
    return ' '.join(value.split())


def edit_counts(reference, hypothesis):
    """Unit-cost Levenshtein. Ties: match, substitution, deletion, insertion."""
    # Cells hold errors, substitutions, deletions, insertions, matches.
    previous = [(j, 0, 0, j, 0) for j in range(len(hypothesis) + 1)]
    for i, token in enumerate(reference, 1):
        current = [(i, 0, i, 0, 0)]
        for j, other in enumerate(hypothesis, 1):
            diagonal = previous[j - 1]
            if token == other:
                current.append((*diagonal[:4], diagonal[4] + 1))
                continue
            deletion, insertion = previous[j], current[j - 1]
            choices = [(diagonal[0]+1, diagonal[1]+1, diagonal[2], diagonal[3], diagonal[4]),
                       (deletion[0]+1, deletion[1], deletion[2]+1, deletion[3], deletion[4]),
                       (insertion[0]+1, insertion[1], insertion[2], insertion[3]+1, insertion[4])]
            current.append(min(choices, key=lambda entry: entry[0]))
        previous = current
    return previous[-1]


def summary(counts, reference_units, hypothesis_units):
    errors, substitutions, deletions, insertions, matches = counts
    return {'referenceUnits': reference_units, 'hypothesisUnits': hypothesis_units,
            'errors': errors, 'substitutions': substitutions, 'deletions': deletions,
            'insertions': insertions, 'matches': matches,
            'errorRate': errors / reference_units if reference_units else None}


def evaluate(document, policy):
    if not isinstance(document, dict) or set(document) != {'schemaVersion', 'items'} or type(document['schemaVersion']) is not int or document['schemaVersion'] != 1:
        raise EvaluationError('invalid_schema')
    items = document['items']
    if not isinstance(items, list) or not 1 <= len(items) <= MAX_ITEMS:
        raise EvaluationError('invalid_items')
    prepared, cells = [], 0
    for item in items:
        if not isinstance(item, dict) or set(item) != {'reference', 'hypothesis'}:
            raise EvaluationError('invalid_pair')
        reference, hypothesis = normalize(item['reference'], policy), normalize(item['hypothesis'], policy)
        words, chars = (reference.split(), hypothesis.split()), (reference, hypothesis)
        for left, right in (words, chars):
            cells += (len(left) + 1) * (len(right) + 1)
        if cells > MAX_CELLS:
            raise EvaluationError('evaluation_budget_exceeded')
        prepared.append((words, chars))
    totals, lengths, empty = [[0] * 5 for _ in range(2)], [[0, 0] for _ in range(2)], [0, 0]
    for pair in prepared:
        for index, (left, right) in enumerate(pair):
            counts = edit_counts(left, right)
            totals[index] = [a+b for a, b in zip(totals[index], counts)]
            lengths[index][0] += len(left)
            lengths[index][1] += len(right)
            empty[index] += not left
    return {'schemaVersion': 1, 'evaluatorVersion': 'wer-cer-v1', 'normalization': policy,
            'unicodeVersion': unicodedata.unidata_version,
            'aggregation': 'sum-segment-errors-divided-by-sum-reference-units',
            'characterUnit': 'unicode-code-point-including-normalized-spaces',
            'alignment': 'unit-cost; ties match-substitution-deletion-insertion; no cross-segment alignment',
            'segmentCount': len(items), 'emptyReferenceSegments': empty[0],
            'word': summary(totals[0], *lengths[0]), 'character': summary(totals[1], *lengths[1]),
            'transcriptContentIncluded': False}


def read_input(path):
    if path.is_symlink() or not path.is_file() or path.stat().st_size > MAX_BYTES:
        raise EvaluationError('invalid_input_file')
    with path.open("rb") as stream:
        data = stream.read(MAX_BYTES + 1)
    if len(data) > MAX_BYTES:
        raise EvaluationError('oversized_input')
    def unique_keys(pairs):
        result = {}
        for key, value in pairs:
            if key in result:
                raise EvaluationError('duplicate_json_key')
            result[key] = value
        return result
    return json.loads(data, object_pairs_hook=unique_keys)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('input', type=Path)
    parser.add_argument('--normalization', required=True, choices=['literal', 'speech'])
    args = parser.parse_args()
    try:
        report = evaluate(read_input(args.input), args.normalization)
        print(json.dumps(report, ensure_ascii=False, indent=2, allow_nan=False))
    except (EvaluationError, OSError, ValueError, RecursionError):
        print('Não foi possível avaliar. Confira formato, limites e política de normalização; nenhum texto foi incluído no erro.', file=sys.stderr)
        return 1
    return 0


if __name__ == '__main__':
    sys.exit(main())
