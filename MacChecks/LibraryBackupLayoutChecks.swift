import AppKit
import Foundation
import SwiftUI

@main struct LibraryBackupLayoutChecks {
    @MainActor static func main() throws {
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        precondition(NSApplication.shared.activationPolicy() == .prohibited)
        let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("build/backup-review-2026-10-23/mac")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        var count = 0
        for scheme in [ColorScheme.light, .dark] {
            for width in [560.0, 800.0] {
                let controller = LibraryBackupController()
                let content = Form {
                    LibraryBackupSection(controller: controller, includeAudio: .constant(true), recordingCount: 2,
                        captureActive: false, start: { preconditionFailure("Render não pode iniciar backup") },
                        save: { _ in preconditionFailure("Render não pode salvar") })
                }.formStyle(.grouped).environment(\.colorScheme, scheme)
                    .environment(\.locale, Locale(identifier: "pt_BR"))
                    .frame(width: width, height: 840).background(Color(nsColor: .windowBackgroundColor))
                let host = NSHostingView(rootView: content); host.sizingOptions = []
                let window = NSWindow(contentRect: CGRect(x: -20_000, y: -20_000, width: width, height: 840), styleMask: [.borderless], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                window.contentView = host; host.frame = CGRect(x: 0, y: 0, width: width, height: 840)
                host.layoutSubtreeIfNeeded(); RunLoop.current.run(until: Date().addingTimeInterval(0.15)); host.layoutSubtreeIfNeeded()
                guard let image = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw LibraryBackupError.invalid }
                host.cacheDisplay(in: host.bounds, to: image)
                guard let bytes = image.representation(using: .png, properties: [:]), bytes.count > 1_000 else { throw LibraryBackupError.invalid }
                try bytes.write(to: output.appendingPathComponent("backup-\(scheme)-\(Int(width)).png"), options: .atomic)
                precondition(!controller.isPreparing && controller.preparedURL == nil)
                window.close(); count += 1
            }
        }
        print("PASS: \(count) renders nativos Mac claro/escuro e 560/800 pt, sem biblioteca pessoal, exportação, nuvem ou janela ativa.")
    }
}
