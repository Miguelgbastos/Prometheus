#!/bin/bash
set -euo pipefail
task_root="$(cd "$(dirname "$0")/.." && pwd)"
task_binary="$(mktemp /private/tmp/prometheus-der.XXXXXX)"
trap 'rm -f "$task_binary"' EXIT
xcrun swiftc -swift-version 6 -parse-as-library \
  "$task_root/MacChecks/AcousticReferenceEvaluation.swift" \
  "$task_root/MacChecks/DiarizationErrorEvaluation.swift" \
  "$task_root/MacChecks/DiarizationCheckpointEvaluation.swift" \
  "$task_root/MacChecks/DiarizationErrorTool.swift" -o "$task_binary"
"$task_binary" "$@"
