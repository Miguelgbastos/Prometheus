#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
task_binary="$(mktemp /private/tmp/prometheus-call-check.XXXXXX)"
trap 'rm -f "$task_binary"' EXIT
xcrun swiftc -swift-version 6 -default-isolation MainActor -target arm64-apple-macos27.0 -parse-as-library \
  Presenca/AudioErrors.swift Presenca/M4AContinuationRecorder.swift MacChecks/M4AContinuationChecks.swift -o "$task_binary"
"$task_binary"
