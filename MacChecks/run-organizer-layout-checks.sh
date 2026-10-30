#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
task_binary="$(mktemp /private/tmp/prometheus-organizer-layout.XXXXXX)"
trap 'rm -f "$task_binary"' EXIT
xcrun swiftc -swift-version 6 -default-isolation MainActor \
  -D PROMETHEUS_PURE_ANALYSIS_CHECKS -D PROMETHEUS_ORGANIZER_LAYOUT_CHECKS \
  -target arm64-apple-macos27.0 -parse-as-library \
  Presenca/MeetingAnalysisPrompt.swift Presenca/MeetingOrganizerContracts.swift \
  Presenca/CloudMacWorkContracts.swift Presenca/SystemOrganizerIntegration.swift \
  PrometheusMac/CloudRecordingContracts.swift PrometheusMac/MacOrganizerIntegration.swift \
  PrometheusMac/MacOrganizerViews.swift MacChecks/MacOrganizerLayoutChecks.swift \
  -o "$task_binary"
"$task_binary"
