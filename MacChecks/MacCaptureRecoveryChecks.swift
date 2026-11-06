import AppKit
import AVFoundation
import SwiftUI

@MainActor enum MacCaptureRecoveryChecks {
    static func run(root: URL) async throws {
        try await emptySessionArchiving(root: root.appendingPathComponent("EmptySessionArchive"))
        let sourceRoot = root.appendingPathComponent("RecoveryLibrary")
        let store = MacLocalRecordingStore(root: sourceRoot)
        let draft = MacCaptureDraft(id: UUID(), createdAt: .now, title: "Reunião interrompida de demonstração")
        let audio = try await store.begin(draft)
        try Data([1, 2, 3]).write(to: audio)
        var issue = try await store.recoveryIssues()
        precondition(issue.count == 1 && issue[0].canRetry)
        let emptyDraft = MacCaptureDraft(id: UUID(), createdAt: .now, title: "Sessão vazia", captureMode: .online)
        let emptyAudio = try await store.begin(emptyDraft)
        let emptyMovie = emptyAudio.deletingLastPathComponent().appendingPathComponent("online-sources.mov")
        try Data().write(to: emptyMovie)
        issue = try await store.recoveryIssues()
        let emptyIssue = issue.first { $0.id == emptyDraft.id }!
        precondition(!emptyIssue.canRetry && !emptyIssue.hasAudioData)
        do { _ = try await store.recoverSession(emptyDraft.id); preconditionFailure("Tentou recuperar arquivo vazio") } catch {}
        let emptyBytes = try Data(contentsOf: emptyMovie)
        precondition(emptyBytes.isEmpty)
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
        precondition(Set(remaining.map(\.id)) == [draft.id, emptyDraft.id])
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
        print("PASS: inspect/retry/export, reversible empty-session archiving across restart, warning dismissal, late audio reappears, unsafe/nonempty sessions refused; originals unchanged; native light/dark renders. Synthetic files only.")
    }
    private static func emptySessionArchiving(root: URL) async throws {
        let store = MacLocalRecordingStore(root: root)
        let draft = MacCaptureDraft(id: UUID(), createdAt: .now, title: "Vazia arquivável", captureMode: .online)
        let url = try await store.begin(draft)
        let folder = url.deletingLastPathComponent(), movie = folder.appendingPathComponent("online-sources.mov")
        let draftURL = folder.appendingPathComponent("capture.json")
        try Data().write(to: movie)
        let originalDraft = try Data(contentsOf: draftURL)
        // Exportação de diagnóstico aceita zero bytes explicitamente;
        // o backup normal continua recusando um original vazio.
        do {
            let writer = try PortableZipWriter(url: root.appendingPathComponent("empty-default-rejected.zip"))
            do { _ = try writer.add(file: movie, path: "audio.m4a", allowedRoot: folder); preconditionFailure("Backup aceitou original vazio") }
            catch LibraryBackupError.audioUnavailable {}
        }
        _ = try await store.recordings(recoverInterrupted: true)
        let warningBefore = await store.recoveryWarning
        precondition(warningBefore != nil)
        try await store.archiveEmptySession(draft.id)
        _ = try await store.recordings(recoverInterrupted: true)
        let warningAfter = await store.recoveryWarning
        let visible = try await store.recoveryIssues()
        precondition(warningAfter == nil && visible.isEmpty)
        let reopened = MacLocalRecordingStore(root: root)
        _ = try await reopened.recordings(recoverInterrupted: true)
        let reopenedWarning = await reopened.recoveryWarning
        let afterRestart = try await reopened.recoveryIssues()
        let archived = try await reopened.recoveryIssues(includeArchived: true)
        precondition(reopenedWarning == nil && afterRestart.isEmpty && archived.count == 1 && archived[0].isArchived)
        let originalAfter = try Data(contentsOf: draftURL), emptyAudio = try Data(contentsOf: movie)
        precondition(originalAfter == originalDraft && emptyAudio.isEmpty)
        let export = try await reopened.recoveryArchive(draft.id)
        let zip = try Data(contentsOf: export)
        precondition(zip.range(of: Data("online-sources.mov".utf8)) != nil)
        await reopened.discardRecoveryArchive(export)
        try await reopened.restoreEmptySessionNotice(draft.id)
        _ = try await reopened.recordings(recoverInterrupted: true)
        let restored = try await reopened.recoveryIssues(), restoredWarning = await reopened.recoveryWarning
        precondition(restored.count == 1 && !restored[0].isArchived && restoredWarning != nil)
        try await reopened.archiveEmptySession(draft.id)
        // Mesmo um marcador legítimo nunca esconde áudio surgido depois.
        try Data([1, 2, 3]).write(to: movie)
        let changed = try await reopened.recoveryIssues()
        precondition(changed.count == 1 && changed[0].canRetry && !changed[0].isArchived && !changed[0].canArchiveEmpty)
        do { try await reopened.archiveEmptySession(draft.id); preconditionFailure("Arquivou sessão com áudio") }
        catch MacCaptureError.invalidAudio {}
        let growingBytes = try Data(contentsOf: movie)
        precondition(growingBytes == Data([1, 2, 3]))
        try Data().write(to: movie)
        let marker = folder.appendingPathComponent("empty-session-archived.json")
        try Data("corrompido".utf8).write(to: marker)
        let corrupt = try await reopened.recoveryIssues()
        precondition(corrupt.count == 1 && !corrupt[0].isArchived)
        let outside = root.appendingPathComponent("outside.m4a")
        try Data([5, 6, 7]).write(to: outside)
        let unsafe = folder.appendingPathComponent("unsafe.m4a")
        try FileManager.default.createSymbolicLink(at: unsafe, withDestinationURL: outside)
        do { try await reopened.archiveEmptySession(draft.id); preconditionFailure("Arquivou pasta insegura") }
        catch MacCaptureError.invalidAudio {}
        let outsideAfter = try Data(contentsOf: outside)
        precondition(outsideAfter == Data([5, 6, 7]))
        try FileManager.default.removeItem(at: unsafe)
        let unknown = folder.appendingPathComponent("other-audio.caf")
        try Data([8]).write(to: unknown)
        do { try await reopened.archiveEmptySession(draft.id); preconditionFailure("Ignorou arquivo desconhecido") }
        catch MacCaptureError.invalidAudio {}
    }

}
