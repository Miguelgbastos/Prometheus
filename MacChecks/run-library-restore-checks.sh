#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
task_binary="$(mktemp /private/tmp/prometheus-mac-restore.XXXXXX)"
trap 'rm -f "$task_binary"' EXIT
xcrun swiftc -g -swift-version 6 -default-isolation MainActor \
  -target arm64-apple-macos27.0 -parse-as-library \
  Presenca/MeetingAnalysisPrompt.swift Presenca/CloudUserSettings.swift Presenca/MeetingOrganizerContracts.swift \
  Presenca/SpeechTimedTextSegmentation.swift Presenca/CloudMacWorkContracts.swift \
  Presenca/CloudMeetingMetadata.swift Presenca/CloudMacTranscription.swift \
  Presenca/CloudRecordingDeletion.swift PrometheusMac/MacRecordingDeletion.swift \
  PrometheusMac/CloudRecordingContracts.swift PrometheusMac/MacTranscription.swift \
  PrometheusMac/MacTranscriptionDelivery.swift PrometheusMac/MacAudioArtifactStore.swift \
  PrometheusMac/MacLibraryCache.swift Presenca/ExternalAudioImport.swift PrometheusMac/MacLocalRecordingStore.swift \
  PrometheusMac/MacRecordingController.swift PrometheusMac/MacOnlineRecording.swift PrometheusMac/CloudRecordingImport.swift \
  PrometheusMac/MacRefinementCoordinator.swift Presenca/SystemOrganizerIntegration.swift \
  Presenca/PortableZipWriter.swift Presenca/LibraryBackup.swift Presenca/LibraryBackupInspection.swift \
  Presenca/LibraryRestoreTransfer.swift PrometheusMac/MacLibraryRestoreTransfer.swift \
  PrometheusMac/MacLibraryRestore.swift PrometheusMac/MacLibraryRestoreView.swift \
  MacChecks/MacLibraryRestoreChecks.swift -o "$task_binary"
"$task_binary"
