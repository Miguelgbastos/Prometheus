#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
task_binary="$(mktemp /private/tmp/prometheus-reading-sync.XXXXXX)"
trap 'rm -f "$task_binary"' EXIT
xcrun swiftc -swift-version 6 -default-isolation MainActor \
  -target arm64-apple-macos27.0 -parse-as-library \
  Presenca/MeetingAnalysisPrompt.swift Presenca/CloudUserSettings.swift \
  Presenca/MeetingOrganizerContracts.swift \
  Presenca/PortableZipWriter.swift Presenca/LibraryBackup.swift Presenca/LibraryBackupInspection.swift \
  Presenca/LibraryRestoreTransfer.swift PrometheusMac/MacLibraryRestore.swift PrometheusMac/MacLibraryRestoreTransfer.swift \
  Presenca/SpeechTimedTextSegmentation.swift \
  Presenca/CloudMacWorkContracts.swift Presenca/CloudRecordingDeletion.swift \
  Presenca/CloudMeetingMetadata.swift \
  PrometheusMac/CloudRecordingContracts.swift PrometheusMac/CloudMacTranscription.swift \
  PrometheusMac/MacTranscription.swift PrometheusMac/MacRefinementCoordinator.swift \
  PrometheusMac/MacLibraryCache.swift PrometheusMac/MacLibrarySearch.swift \
  PrometheusMac/MacRecordingDeletion.swift PrometheusMac/MacTranscriptionDelivery.swift \
  PrometheusMac/MacAudioArtifactStore.swift Presenca/ExternalAudioImport.swift PrometheusMac/MacLocalRecordingStore.swift \
  PrometheusMac/MacRecordingController.swift PrometheusMac/MacOnlineRecording.swift \
  PrometheusMac/CloudRecordingImport.swift PrometheusMac/MacMeetingExport.swift \
  MacChecks/MacReadingSearchSyncChecks.swift -o "$task_binary"
"$task_binary"
