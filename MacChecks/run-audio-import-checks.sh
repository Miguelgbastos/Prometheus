#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
xcrun swiftc -swift-version 6 -default-isolation MainActor \
  -target arm64-apple-macos27.0 -parse-as-library \
  Presenca/MeetingAnalysisPrompt.swift \
  Presenca/MeetingOrganizerContracts.swift \
  Presenca/CloudMacWorkContracts.swift \
  PrometheusMac/CloudRecordingContracts.swift PrometheusMac/MacAudioArtifactStore.swift \
  MacChecks/MacAudioImportChecks.swift -o /private/tmp/prometheus-mac-audio-import-checks
/private/tmp/prometheus-mac-audio-import-checks
