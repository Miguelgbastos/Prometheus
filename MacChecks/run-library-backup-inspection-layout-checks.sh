#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
task_binary="$(mktemp /private/tmp/prometheus-inspection-layout.XXXXXX)"
trap 'rm -f "$task_binary"' EXIT
xcrun swiftc -swift-version 6 -default-isolation MainActor \
  -target arm64-apple-macos27.0 -parse-as-library \
  Presenca/MeetingAnalysisPrompt.swift Presenca/CloudUserSettings.swift Presenca/MeetingOrganizerContracts.swift \
  Presenca/SpeechTimedTextSegmentation.swift Presenca/CloudMacWorkContracts.swift \
  Presenca/CloudRecordingDeletion.swift Presenca/CloudMeetingMetadata.swift \
  Presenca/CloudMacTranscription.swift \
  Presenca/SystemOrganizerIntegration.swift PrometheusMac/CloudRecordingContracts.swift \
  PrometheusMac/MacLibraryCache.swift PrometheusMac/MacTranscription.swift \
  PrometheusMac/MacRefinementCoordinator.swift Presenca/PortableZipWriter.swift \
  Presenca/LibraryBackup.swift Presenca/LibraryBackupInspection.swift Presenca/LibraryBackupInspectionView.swift \
  MacChecks/LibraryBackupInspectionLayoutChecks.swift -o "$task_binary"
"$task_binary"
