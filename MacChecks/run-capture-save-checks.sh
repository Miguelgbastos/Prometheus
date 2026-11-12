#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
task_root="$(mktemp -d /private/tmp/prometheus-capture-save.XXXXXX)"
trap 'rm -rf "$task_root"' EXIT
python3 - "$task_root" <<'PY'
from pathlib import Path
import shutil, sys
root = Path(sys.argv[1])
src = root / 'Sources/Prometheus'
tests = root / 'Tests/PrometheusTests'
src.mkdir(parents=True); tests.mkdir(parents=True)
# Compile unchanged capture/persistence code and the same test file used by
# the iPhone target. The UIKit engine test runs only in the iOS test suite.
for name in ['Domain.swift', 'AudioErrors.swift', 'AudioTimeline.swift',
             'CaptureManifest.swift', 'AtomicSegmentFinalizer.swift', 'RecoveryScanner.swift',
             'M4AContinuationRecorder.swift', 'RecordingFileManager.swift',
             'RecordingRecoveryManager.swift', 'CaptureFailureDiagnostics.swift',
             'RecordingDraftPersistence.swift', 'MeetingOrganizerContracts.swift',
             'ProcessingPolicy.swift', 'MeetingAnalysisPrompt.swift']:
    shutil.copyfile(Path('Presenca') / name, src / name)
shutil.copyfile('PresencaTests/CaptureSaveRecoveryTests.swift', tests / 'CaptureSaveRecoveryTests.swift')
organizer = Path('Presenca/SystemOrganizerIntegration.swift').read_text()
kind = organizer[organizer.index('nonisolated enum AnalysisItemKind'):organizer.index('/// Dados mínimos')]
(src / 'AnalysisItemKind.swift').write_text('import Foundation\n' + kind)
# Unrelated Cloud result decoding is deliberately excluded from this local
# harness. These fixtures are not evidence of sync or version-selection quality.
(src / 'UnusedCloudFixtures.swift').write_text('''import Foundation
struct CloudMacTranscription: Codable {}
@MainActor enum MeetingMacPayloadCache {
 static func decode(_ data: Data, id: UUID) -> CloudMacTranscription? { nil }
}
extension JSONDecoder {
 nonisolated static var prometheusCloudDecoder: JSONDecoder { JSONDecoder() }
}
''')
(root / 'Package.swift').write_text('''// swift-tools-version: 6.2
import PackageDescription
let settings: [SwiftSetting] = [.defaultIsolation(MainActor.self), .define("PROMETHEUS_PURE_ANALYSIS_CHECKS")]
let package = Package(name: "PrometheusCaptureChecks", platforms: [.macOS(.v26)], targets: [
 .target(name: "Prometheus", swiftSettings: settings),
 .testTarget(name: "PrometheusTests", dependencies: ["Prometheus"], swiftSettings: settings)
])
''')
PY
swift test --package-path "$task_root"
