import AppKit
import AVFoundation
import SwiftUI

@MainActor enum MacCaptureRecoveryChecks {
    static func run(root: URL) async throws {
        let sourceRoot = root.appendingPathComponent("RecoveryLibrary")
        let store = MacLocalRecordingStore(root: sourceRoot)
        let draft = MacCaptureDraft(id: UUID(), createdAt: .now, title: "Reunião interrompida de demonstração")
        let audio = try await store.begin(draft)
        try Data([1, 2, 3]).write(to: audio)
        let issue = try await store.recoveryIssues()
        precondition(issue.count == 1 && issue[0].canRetry)
        do { _ = try await store.recoverSession(draft.id); preconditionFailure("Áudio inválido aceito") } catch {}
        let unchanged = try Data(contentsOf: audio)
        precondition(unchanged == Data([1, 2, 3]))
        let archive = try await store.recoveryArchive(draft.id)
        let zip = try Data(contentsOf: archive)
        precondition(zip.starts(with: [0x50, 0x4b]) && zip.range(of: Data("audio.m4a".utf8)) != nil)
        await store.discardRecoveryArchive(archive)
        precondition(!FileManager.default.fileExists(atPath: archive.path))
        let outside = root.appendingPathComponent("outside.txt")
        try Data("Não exportar".utf8).write(to: outside)
        let link = audio.deletingLastPathComponent().appendingPathComponent("unsafe-link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        do { _ = try await store.recoveryArchive(draft.id); preconditionFailure("Exportou link externo") }
        catch LibraryBackupError.unsafeFile {}
        try FileManager.default.removeItem(at: link)

        // Copia AAC sintético já codificado pelo teste, simulando diário
        // válido e metadados interrompidos. O áudio permanece byte a byte.
        let validDraft = MacCaptureDraft(id: UUID(), createdAt: .now, title: "Sessão recuperável")
        let validAudio = try await store.begin(validDraft)
        let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
        do {
            let output = try AVAudioFile(forWriting: validAudio, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1])
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_000)!
            buffer.frameLength = 16_000
            for i in 0..<16_000 { buffer.floatChannelData![0][i] = Float(sin(Double(i) * 0.1) * 0.2) }
            try output.write(from: buffer)
        }
        let before = try Data(contentsOf: validAudio)
        let invalidMetadata = validAudio.deletingLastPathComponent().appendingPathComponent("recording.json")
        try Data("interrompido".utf8).write(to: invalidMetadata)
        let recovered = try await store.recoverSession(validDraft.id)
        let after = try Data(contentsOf: validAudio)
        precondition(recovered.envelope.id == validDraft.id && after == before)
        let remaining = try await store.recoveryIssues()
        precondition(remaining.map(\.id) == [draft.id])
        let cloud = EmptyCaptureCloud()
        let library = CloudLibraryViewModel(importer: cloud,
            cache: MacLibraryCache(root: root.appendingPathComponent("RecoveryCache")),
            transcriptionDelivery: MacTranscriptionDelivery(root: root.appendingPathComponent("RecoveryDelivery")),
            deletionJournal: RecordingDeletionJournal(root: root.appendingPathComponent("RecoveryDeletions")),
            deletionPurger: MacRecordingDeletionPurger(root: root), localRecordingStore: store)
        let controller = MacRecordingController(store: store, permission: { false }, factory: { _ in preconditionFailure("Render abriu microfone") })
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        let renders = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("build/capture-recovery-review-2026-10-30")
        try FileManager.default.createDirectory(at: renders, withIntermediateDirectories: true)
        let previousAppearance = NSApp.appearance
        defer { NSApp.appearance = previousAppearance }
        for scheme in [ColorScheme.light, .dark] {
            NSApp.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            let view = NSHostingView(rootView: MacCaptureRecoveryView(library: library, recording: controller, initialIssues: issue).environment(\.colorScheme, scheme))
            let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 680, height: 580), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; window.contentView = view
            window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            view.appearance = window.appearance
            view.frame = window.contentView!.bounds
            window.orderFront(nil); view.layoutSubtreeIfNeeded()
            guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw MacCaptureError.invalidAudio }
            view.cacheDisplay(in: view.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])!.write(to: renders.appendingPathComponent("recovery-\(scheme == .dark ? "dark" : "light").png"))
            window.close()
        }
        precondition(controller.state == .idle)
        print("PASS: inspect/retry/export of interrupted sessions; invalid audio unchanged; corrupt metadata recoverable; symlink rejected; native light/dark renders. Synthetic files only.")
    }
}
