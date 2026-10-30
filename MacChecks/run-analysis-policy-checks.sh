#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
task_binary="$(mktemp /private/tmp/prometheus-analysis-policy.XXXXXX)"
trap 'rm -f "$task_binary"' EXIT
CLANG_MODULE_CACHE_PATH=/private/tmp/prometheus-analysis-policy-module-cache \
xcrun swiftc -swift-version 6 -default-isolation MainActor \
  -D PROMETHEUS_PURE_ANALYSIS_CHECKS -target arm64-apple-macos27.0 -parse-as-library \
  Presenca/MeetingAnalysisPrompt.swift Presenca/MeetingOrganizerContracts.swift \
  MacChecks/MeetingAnalysisPolicyChecks.swift -o "$task_binary"
"$task_binary"
