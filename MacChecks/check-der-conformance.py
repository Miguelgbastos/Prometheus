#!/usr/bin/env python3
"""Compare our offline DER with a pinned independent md-eval implementation.

Synthetic intervals only. No recording/checkpoint/audio input, third-party
Python packages or network during evaluation. Download is explicit opt-in.
"""
import argparse
import hashlib
import json
import math
from pathlib import Path
import random
import re
import subprocess
import sys
import tempfile
import urllib.request

ROOT = Path(__file__).resolve().parent.parent
REVISION = "e02f949ac6592279300a2c33d03daf9e0c12fd27"
REFERENCE_SHA256 = "872aa955cbc3d57e6d4fd6fe2e699791739c1cb716cc89105bb4717415b9400d"
REFERENCE_URL = f"https://raw.githubusercontent.com/nryant/dscore/{REVISION}/scorelib/md-eval-22.pl"
REFERENCE = ROOT / "build/der-reference/md-eval-22.pl"
COMPONENTS = {
    "SCORED SPEAKER TIME": "referenceSpeakerSeconds",
    "MISSED SPEAKER TIME": "missedSpeakerSeconds",
    "FALARM SPEAKER TIME": "falseAlarmSpeakerSeconds",
    "SPEAKER ERROR TIME": "confusionSpeakerSeconds",
}


class ConformanceError(Exception):
    pass


def checked_reference(path):
    if path.is_symlink() or not path.is_file() or path.stat().st_size > 1024 * 1024:
        raise ConformanceError("reference_missing_or_unsafe")
    if hashlib.sha256(path.read_bytes()).hexdigest() != REFERENCE_SHA256:
        raise ConformanceError("reference_checksum_mismatch")
    return path


def fetch_reference():
    if REFERENCE.exists() or REFERENCE.is_symlink():
        return checked_reference(REFERENCE)  # Never replace an unknown file.
    with urllib.request.urlopen(REFERENCE_URL, timeout=30) as response:
        if response.url != REFERENCE_URL:
            raise ConformanceError("unexpected_download_destination")
        data = response.read(1024 * 1024 + 1)
    if len(data) > 1024 * 1024 or hashlib.sha256(data).hexdigest() != REFERENCE_SHA256:
        raise ConformanceError("download_checksum_mismatch")
    REFERENCE.parent.mkdir(parents=True, exist_ok=True)
    # Exclusive creation also protects against a concurrent replacement.
    with REFERENCE.open("xb") as stream:
        stream.write(data)
    return checked_reference(REFERENCE)


def parse_reference(output):
    # Only the ALL block: never confuse per-file/per-speaker subtotals.
    marker = "*** Performance analysis for Speaker Diarization for ALL ***"
    if output.count(marker) != 1:
        raise ConformanceError("reference_summary_missing_or_duplicated")
    summary = output.split(marker, 1)[1]
    values = {}
    for label, field in COMPONENTS.items():
        matches = re.findall(r"^" + re.escape(label) + r"\s*=\s*([^\s]+)\s+secs\s*$", summary, re.M)
        if len(matches) != 1:
            raise ConformanceError("reference_component_missing_or_duplicated")
        number = float(matches[0])
        if not math.isfinite(number) or number < 0:
            raise ConformanceError("invalid_reference_component")
        values[field] = number
    return values


def compare_components(actual, expected):
    for field, target in expected.items():
        value = actual.get(field)
        if isinstance(value, bool) or not isinstance(value, (int, float)) or not math.isfinite(value):
            raise ConformanceError("invalid_swift_component")
        if not math.isclose(value, target, rel_tol=1e-10, abs_tol=1e-6):
            return False
    duration = expected["referenceSpeakerSeconds"]
    if duration == 0:
        return actual.get("diarizationErrorRate") is None
    error = sum(expected[field] for field in COMPONENTS.values() if field != "referenceSpeakerSeconds") / duration
    value = actual.get("diarizationErrorRate")
    return isinstance(value, (int, float)) and not isinstance(value, bool) and math.isfinite(value) and math.isclose(value, error, abs_tol=1e-6)


def turn(speaker, start, end):
    return {"speakerID": speaker, "start": start, "end": end}


def fixtures():
    a = [turn("a", 0, 5), turn("b", 5, 10)]
    examples = [
        ("permutation", a, [turn("y", 0, 5), turn("x", 5, 10)]),
        ("merged", a, [turn("x", 0, 10)]),
        ("split", [turn("a", 0, 10)], [turn("x", 0, 5), turn("y", 5, 10)]),
        ("missed_all", a, []),
        ("false_alarm_exceeds_one", [turn("a", 0, 2)], [turn("x", 0, 10)]),
        ("overlap_missed", [turn("a", 0, 10), turn("b", 5, 10)], [turn("x", 0, 10)]),
        ("overlap_perfect", [turn("a", 0, 10), turn("b", 5, 10)], [turn("x", 0, 10), turn("y", 5, 10)]),
        ("extra_overlap", [turn("a", 0, 10)], [turn("x", 0, 10), turn("y", 0, 10)]),
        ("duplicate_voice", [turn("a", 0, 10), turn("a", 2, 8)], [turn("x", 0, 10), turn("x", 0, 10)]),
        ("empty_reference", [], [turn("x", 0, 10)]),
        ("silence", [], []),
        ("identity_swaps", a, [turn("x", 0, 2.5), turn("y", 2.5, 7.5), turn("x", 7.5, 10)]),
        ("touching_boundaries", [turn("a", 0, 5), turn("a", 5, 10)], [turn("x", 0, 10)]),
        ("three_simultaneous", [turn("a", 0, 10), turn("b", 0, 10), turn("c", 0, 10)], [turn("x", 0, 10), turn("y", 0, 10)]),
        ("decimal_boundaries", [turn("a", 0.1, 3.3), turn("b", 3.3, 9.9)], [turn("x", 0.1, 4.4), turn("y", 4.4, 9.9)]),
        ("decimal_overlap", [turn("a", 0.1, 9.9), turn("b", 1.7, 3.3), turn("c", 3.3, 6.7)], [turn("x", 0, 9.8), turn("y", 2.1, 4.3)]),
    ]
    for name, refs, hyps in examples:
        yield name, {"durationSeconds": 10, "reference": refs, "predicted": hyps}
    rng = random.Random(20261105)
    for index in range(200):
        def intervals(prefix):
            result = []
            for speaker in range(rng.randint(1, 6)):
                for _ in range(rng.randint(1, 6)):
                    start = rng.randint(0, 79)
                    end = rng.randint(start + 1, 80)
                    result.append(turn(f"{prefix}{speaker}", start / 4, end / 4))
            return result
        yield f"grid_{index:03}", {"durationSeconds": 20, "reference": intervals("r"), "predicted": intervals("h")}


def write_rttm(path, intervals):
    # Input comes only from the fixed synthetic fixture generator above.
    labels = {label: f"v{i}" for i, label in enumerate(sorted({x["speakerID"] for x in intervals}))}
    path.write_text("".join(
        f'SPEAKER sample 1 {x["start"]:.6f} {x["end"]-x["start"]:.6f} <NA> <NA> {labels[x["speakerID"]]} <NA> <NA>\n'
        for x in sorted(intervals, key=lambda x: (x["start"], x["end"], x["speakerID"]))
    ))


def run(reference):
    reference = checked_reference(reference).resolve()
    reference_bytes = reference.read_bytes()
    if hashlib.sha256(reference_bytes).hexdigest() != REFERENCE_SHA256:
        raise ConformanceError("reference_changed_after_validation")
    with tempfile.TemporaryDirectory(prefix="prometheus-der-conformance-") as temporary:
        root = Path(temporary)
        # Execute the verified bytes from our private temporary directory,
        # not a shared cache that might be replaced during the case loop.
        reference = root / "md-eval-22.pl"
        reference.write_bytes(reference_bytes)
        binary = root / "evaluate"
        sources = [ROOT / "MacChecks" / name for name in ["AcousticReferenceEvaluation.swift", "DiarizationErrorEvaluation.swift", "DiarizationCheckpointEvaluation.swift", "DiarizationErrorTool.swift"]]
        subprocess.run(["xcrun", "swiftc", "-swift-version", "6", "-parse-as-library", *map(str, sources), "-o", str(binary)], capture_output=True, check=True, timeout=120)
        checked = 0
        mismatches = []
        not_compared = []
        for name, fixture in fixtures():
            # md-eval emits no ALL summary for files without any reference
            # speaker. Do not invent a zero score or count these as agreement.
            # Our nil-DER semantics remain covered by the Swift unit runner.
            if not fixture["reference"]:
                not_compared.append({"syntheticCase": name, "reason": "md-eval has no summary without reference speech"})
                continue
            source = root / "input.json"
            source.write_text(json.dumps(fixture))
            swift = subprocess.run([str(binary), str(source)], capture_output=True, text=True, check=True, timeout=10)
            actual = json.loads(swift.stdout)
            write_rttm(root / "reference.rttm", fixture["reference"])
            write_rttm(root / "predicted.rttm", fixture["predicted"])
            (root / "evaluation.uem").write_text(f'sample 1 0.000000 {fixture["durationSeconds"]:.6f}\n')
            score = subprocess.run(["/usr/bin/perl", str(reference), "-r", str(root / "reference.rttm"), "-s", str(root / "predicted.rttm"), "-u", str(root / "evaluation.uem"), "-c", "0"], capture_output=True, text=True, check=True, timeout=10)
            expected = parse_reference(score.stdout)
            checked += 1
            if not compare_components(actual, expected):
                mismatches.append({"syntheticCase": name, "swift": {key: actual.get(key) for key in COMPONENTS.values()}, "mdEval": expected})
        return {"schemaVersion": 1, "reference": "md-eval-22.pl / dscore", "referenceRevision": REVISION, "referenceSHA256": REFERENCE_SHA256, "syntheticCases": checked, "notCompared": not_compared, "collarSeconds": 0, "overlapIncluded": True, "componentToleranceSeconds": 1e-6, "passed": not mismatches and checked > 0, "mismatches": mismatches, "realAudioEvaluated": False}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--fetch-reference", action="store_true", help="Download only the pinned public reference, with SHA-256 verification.")
    parser.add_argument("--reference", type=Path, default=REFERENCE)
    args = parser.parse_args()
    try:
        if args.fetch_reference:
            fetch_reference()
        report = run(args.reference)
        print(json.dumps(report, sort_keys=True, indent=2))
        return 0 if report["passed"] else 1
    except (OSError, ValueError, ConformanceError, subprocess.SubprocessError):
        # No raw tool output, labels, file paths or decoder details in errors.
        print("Não foi possível conferir DER. Verifique a referência fixada (--fetch-reference), Perl e Swift. Nenhum áudio foi acessado.", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
