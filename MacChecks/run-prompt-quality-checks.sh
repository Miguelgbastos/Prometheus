#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
task_binary="$(mktemp /private/tmp/prometheus-prompt-quality.XXXXXX)"
trap 'rm -f "$task_binary"' EXIT
xcrun swiftc -swift-version 6 -default-isolation MainActor \
  -target arm64-apple-macos27.0 -parse-as-library \
  Presenca/MeetingAnalysisPrompt.swift Presenca/CloudUserSettings.swift Presenca/CloudMacWorkContracts.swift \
  Presenca/MeetingOrganizerContracts.swift \
  Presenca/SystemOrganizerIntegration.swift \
  Presenca/CloudMeetingMetadata.swift PrometheusMac/CloudRecordingContracts.swift \
  Presenca/CloudRecordingDeletion.swift PrometheusMac/MacRefinementCoordinator.swift \
  MacChecks/MacPromptQualityChecks.swift -o "$task_binary"
"$task_binary"
