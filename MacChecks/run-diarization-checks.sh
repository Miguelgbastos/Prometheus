#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
task_derived="${1:?Informe a pasta DerivedData do projeto já compilado em Debug para Mac}"
task_products="$task_derived/Build/Products/Debug"
task_package="$task_derived/SourcePackages/checkouts/FluidAudio"
test -f "$task_products/FluidAudio.o"
xcrun swiftc -swift-version 6 -default-isolation MainActor \
  -target arm64-apple-macos27.0 -parse-as-library -I "$task_products" -I "$task_products/include" \
  Presenca/MeetingAnalysisPrompt.swift Presenca/CloudUserSettings.swift \
  Presenca/MeetingOrganizerContracts.swift \
  Presenca/SpeechTimedTextSegmentation.swift \
  Presenca/CloudMacWorkContracts.swift \
  -Xcc "-fmodule-map-file=$task_package/Sources/FastClusterWrapper/include/module.modulemap" \
  -Xcc "-fmodule-map-file=$task_package/Sources/MachTaskSelfWrapper/include/module.modulemap" \
  PrometheusMac/CloudRecordingContracts.swift PrometheusMac/CloudMacTranscription.swift \
  PrometheusMac/MacTranscription.swift PrometheusMac/MacRefinementCoordinator.swift \
  Presenca/CloudRecordingDeletion.swift \
  PrometheusMac/MacDiarizationBridge.swift PrometheusMac/MacDiarization.swift \
  PrometheusMac/MacTranscriptPresentation.swift \
  PrometheusMac/MacTranscriptionDelivery.swift \
  Presenca/OnDeviceDiarization.swift MacChecks/MacDiarizationChecks.swift \
  "$task_products/FluidAudio.o" "$task_products/FastClusterWrapper.o" \
  "$task_products/MachTaskSelfWrapper.o" "$task_products/libtext_processing_rs.a" -lc++ \
  -o /private/tmp/prometheus-mac-diarization-checks
/private/tmp/prometheus-mac-diarization-checks
