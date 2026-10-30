import AppKit
import Foundation
import SwiftUI

@main struct LibraryBackupInspectionLayoutChecks {
    @MainActor static func main() async throws {
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("build/backup-inspection-review-2026-10-23/mac")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("inspection-layout-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let document = LibraryBackupDocument(recordingID: UUID(), title: "Reunião de planejamento — exemplo sintético",
            createdAt: Date(timeIntervalSince1970: 1_700_000_000), startedAt: nil, endedAt: nil, duration: 15,
            timeZoneIdentifier: nil, notes: "", transcripts: [], speakers: [], analyses: [], results: [], selectedTranscriptID: nil)
        let url = try LibraryBackupBuilder.build([.init(document: document, audio: [])], includeAudio: false,
            sourceDevice: "Fixture", root: root.appendingPathComponent("exports"))
        let controller = LibraryBackupInspectionController()
        controller.start(url, captureIsActive: { false })
        while controller.isChecking { try await Task.sleep(for: .milliseconds(10)) }
        precondition(controller.result?.meetings.count == 1)
        for scheme in [ColorScheme.light, .dark] {
            for width in [560.0, 800.0] {
                let content = Form {
                    LibraryBackupInspectionContent(controller: controller, captureActive: false,
                        choose: { preconditionFailure("Render não pode abrir arquivo pessoal") })
                }.formStyle(.grouped).environment(\.colorScheme, scheme)
                    .environment(\.locale, Locale(identifier: "pt_BR"))
                    .frame(width: width, height: 1_000).background(Color(nsColor: .windowBackgroundColor))
                let host = NSHostingView(rootView: content); host.sizingOptions = []
                let window = NSWindow(contentRect: CGRect(x: -20_000, y: -20_000, width: width, height: 1_000), styleMask: [.borderless], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                window.contentView = host; host.frame = CGRect(x: 0, y: 0, width: width, height: 1_000)
                host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(150)); host.layoutSubtreeIfNeeded()
                guard let image = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw LibraryBackupError.invalid }
                host.cacheDisplay(in: host.bounds, to: image)
                guard let bytes = image.representation(using: .png, properties: [:]), bytes.count > 1_000 else { throw LibraryBackupError.invalid }
                try bytes.write(to: output.appendingPathComponent("inspection-\(scheme)-\(Int(width)).png"), options: .atomic)
                window.close()
            }
        }
        print("PASS: quatro renders de revisão do ZIP sintético, sem biblioteca pessoal, importação ou janela ativa.")
    }
}
