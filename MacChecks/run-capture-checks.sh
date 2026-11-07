#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
task_binary="$(mktemp /private/tmp/prometheus-mac-capture.XXXXXX)"
trap 'rm -f "$task_binary"' EXIT
xcrun swiftc -swift-version 6 -default-isolation MainActor \
  -target arm64-apple-macos27.0 -parse-as-library \
  Presenca/MeetingAnalysisPrompt.swift Presenca/CloudUserSettings.swift \
  Presenca/MeetingOrganizerContracts.swift \
  Presenca/PortableZipWriter.swift Presenca/LibraryBackup.swift Presenca/LibraryBackupInspection.swift \
  Presenca/LibraryRestoreTransfer.swift PrometheusMac/MacLibraryRestore.swift PrometheusMac/MacLibraryRestoreTransfer.swift \
  Presenca/SystemOrganizerIntegration.swift \
  Presenca/SpeechTimedTextSegmentation.swift \
  Presenca/CloudMacWorkContracts.swift \
  Presenca/CloudMeetingMetadata.swift \
  PrometheusMac/CloudRecordingContracts.swift PrometheusMac/CloudMacTranscription.swift \
  Presenca/CloudRecordingDeletion.swift PrometheusMac/MacRecordingDeletion.swift \
  PrometheusMac/MacTranscription.swift PrometheusMac/MacTranscriptionDelivery.swift \
  PrometheusMac/MacAudioArtifactStore.swift PrometheusMac/MacLibraryCache.swift \
  Presenca/ExternalAudioImport.swift \
  Presenca/ExternalAudioImportView.swift \
  PrometheusMac/MacLocalRecordingStore.swift PrometheusMac/MacCaptureRecovery.swift PrometheusMac/MacCaptureRecoveryView.swift \
  PrometheusMac/MacRecordingController.swift PrometheusMac/MacOnlineRecording.swift \
  PrometheusMac/MacRecordingAppIntents.swift \
  PrometheusMac/CloudRecordingImport.swift PrometheusMac/MacRefinementCoordinator.swift \
  Presenca/RecordingStartButton.swift PrometheusMac/MacRecordingPanel.swift \
  MacChecks/CloudPublicationChecks.swift MacChecks/MacCaptureRecoveryChecks.swift MacChecks/MacExternalAudioImportChecks.swift MacChecks/MacOnlineCaptureChecks.swift MacChecks/MacCaptureChecks.swift -o "$task_binary"
"$task_binary"
