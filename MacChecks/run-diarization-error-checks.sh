#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
task_binary="$(mktemp /private/tmp/prometheus-der-checks.XXXXXX)"
trap 'rm -f "$task_binary"' EXIT
xcrun swiftc -swift-version 6 -parse-as-library \
  MacChecks/AcousticReferenceEvaluation.swift MacChecks/DiarizationErrorEvaluation.swift \
  MacChecks/DiarizationCheckpointEvaluation.swift \
  MacChecks/DiarizationErrorChecks.swift -o "$task_binary"
"$task_binary"
