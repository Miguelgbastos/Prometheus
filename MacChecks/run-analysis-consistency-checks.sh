#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
task_binary="$(mktemp /private/tmp/prometheus-analysis-consistency.XXXXXX)"
trap 'rm -f "$task_binary"' EXIT
xcrun swiftc -swift-version 6 -default-isolation MainActor \
  -target arm64-apple-macos27.0 -parse-as-library \
  Presenca/MeetingAnalysisPrompt.swift Presenca/CloudUserSettings.swift \
  Presenca/MeetingOrganizerContracts.swift \
  Presenca/SpeechTimedTextSegmentation.swift \
  Presenca/CloudMacWorkContracts.swift \
  Presenca/CloudMeetingMetadata.swift \
  PrometheusMac/CloudRecordingContracts.swift Presenca/CloudRecordingDeletion.swift \
  PrometheusMac/MacTranscription.swift PrometheusMac/MacRefinementCoordinator.swift \
  PrometheusMac/MacLibraryCache.swift \
  PrometheusMac/MacMeetingExport.swift MacChecks/MacAnalysisConsistencyChecks.swift \
  -o "$task_binary"
"$task_binary"
