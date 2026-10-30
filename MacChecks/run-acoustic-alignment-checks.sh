#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
task_derived="${1:?Informe a pasta DerivedData do projeto já compilado em Debug para Mac}"
task_products="$task_derived/Build/Products/Debug"
task_package="$task_derived/SourcePackages/checkouts/FluidAudio"
task_binary="$(mktemp /private/tmp/prometheus-acoustic-alignment.XXXXXX)"
task_cache="${CLANG_MODULE_CACHE_PATH:-/private/tmp/prometheus-acoustic-module-cache}"
trap 'rm -f "$task_binary"' EXIT
xcrun swiftc -swift-version 6 -default-isolation MainActor \
  -target arm64-apple-macos27.0 -parse-as-library -module-cache-path "$task_cache" -I "$task_products" -I "$task_products/include" \
  -Xcc "-fmodule-map-file=$task_package/Sources/FastClusterWrapper/include/module.modulemap" \
  -Xcc "-fmodule-map-file=$task_package/Sources/MachTaskSelfWrapper/include/module.modulemap" \
  Presenca/SpeechTimedTextSegmentation.swift Presenca/DiarizationReviewHistory.swift Presenca/OnDeviceDiarization.swift \
  PrometheusMac/MacDiarizationBridge.swift MacChecks/AcousticReferenceEvaluation.swift MacChecks/AcousticAlignmentChecks.swift \
  "$task_products/FluidAudio.o" "$task_products/FastClusterWrapper.o" \
  "$task_products/MachTaskSelfWrapper.o" "$task_products/libtext_processing_rs.a" -lc++ -o "$task_binary"
"$task_binary"
