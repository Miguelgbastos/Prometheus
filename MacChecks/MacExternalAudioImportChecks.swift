import AVFoundation
import SwiftUI
import AppKit

enum MacExternalAudioImportChecks {
    static func run(root: URL) async throws {
        let source = root.appendingPathComponent("Reunião externa.wav")
        let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
        do {
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_000)!
            buffer.frameLength = 16_000
            for index in 0..<16_000 { buffer.floatChannelData![0][index] = Float(sin(Double(index) * 2 * .pi * 440 / 16_000) * 0.2) }
            let file = try AVAudioFile(forWriting: source, settings: [AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false])
            try file.write(from: buffer)
        }
        let original = try Data(contentsOf: source)
        let staging = root.appendingPathComponent("ExternalStage")
        let prepared = try await ExternalAudioImport.prepare(source, root: staging)
        precondition(prepared.manifest.converted)
        let storeRoot = root.appendingPathComponent("ExternalLibrary")
        let store = MacLocalRecordingStore(root: storeRoot)
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let importedAt = Date.now
        let id = try await store.importAudio(prepared, title: "Importada no Mac", date: date)
        let fresh = try await ExternalAudioImport.prepare(source, root: staging)
        let duplicateID = try await store.importAudio(fresh, title: "Não substituir", date: .now)
        let saved = try await store.recordings()
        precondition(id == duplicateID && saved.count == 1 && saved[0].envelope.title == "Importada no Mac")
        precondition(saved[0].envelope.createdAt == date && saved[0].envelope.originDevice == "mac")
        let work = saved[0].envelope.macWorkRequest!
        // The existing CloudKit JSON contract stores ISO8601 to whole seconds.
        precondition(work.requestedAt >= importedAt.addingTimeInterval(-1) && work.requestedAt <= Date.now,
            "Imported work must use import time, not the historical meeting date")
        precondition(abs(work.fallbackAt.timeIntervalSince(work.requestedAt) - 1_800) < 0.01)
        precondition(saved[0].envelope.audio.format == "m4a" && saved[0].envelope.audio.checksum == prepared.manifest.audioHash)
        let sourceAfter = try Data(contentsOf: source)
        precondition(sourceAfter == original)
        let copy = try Data(contentsOf: saved[0].directory.appendingPathComponent("source.wav"))
        precondition(copy == original)
        let reopened = try await MacLocalRecordingStore(root: storeRoot).recordings(recoverInterrupted: true)
        precondition(reopened.count == 1 && reopened[0].envelope == saved[0].envelope)

        let recoveryRoot = root.appendingPathComponent("ExternalRecovery")
        let directory = try await ExternalAudioImport.publish(fresh, beneath: recoveryRoot)
        let draft = MacCaptureDraft(id: fresh.id, createdAt: date, title: "Recuperada",
            importedSourceHash: fresh.manifest.sourceHash)
        try JSONEncoder.prometheusCloudEncoder.encode(draft).write(to: directory.appendingPathComponent("capture.json"))
        let recovered = try await MacLocalRecordingStore(root: recoveryRoot).recordings(recoverInterrupted: true)
        precondition(recovered.count == 1 && recovered[0].envelope.id == fresh.id)

        let cloud = EmptyCaptureCloud()
        let model = CloudLibraryViewModel(importer: cloud,
            cache: MacLibraryCache(root: root.appendingPathComponent("ExternalCache")),
            transcriptionDelivery: MacTranscriptionDelivery(root: root.appendingPathComponent("ExternalDelivery")),
            deletionJournal: RecordingDeletionJournal(root: root.appendingPathComponent("ExternalDeletions")),
            deletionPurger: MacRecordingDeletionPurger(root: root), localRecordingStore: store)
        await model.enableLocalRecordings()
        await model.publishLocalRecordings(); await model.publishLocalRecordings()
        let uploaded = await cloud.uploadedCaptures()
        precondition(uploaded == [id])
        try await render(prepared: prepared)
        try ExternalAudioImport.discard(prepared); try ExternalAudioImport.discard(fresh)
        print("PASS: external WAV → AAC import, original unchanged, duplicate/reopen, durable recovery, one simulated upload and native review renders. No personal audio or iCloud accessed.")
    }
    private static func render(prepared: PreparedExternalAudio) async throws {
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("build/external-audio-import-review-2026-10-28")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for width in [540.0, 760.0] {
            for scheme in [ColorScheme.light, .dark] {
                let copy = try await ExternalAudioImport.prepare(
                    prepared.directory.appendingPathComponent("source.\(prepared.manifest.sourceExtension)"),
                    root: prepared.directory.deletingLastPathComponent().appendingPathComponent("Render"))
                let controller = ExternalAudioImportController(prepared: copy)
                let view = NSHostingView(rootView: ExternalAudioImportView(controller: controller, captureIsActive: { false }) { _, _, _ in
                    preconditionFailure("Rendering must not commit")
                }.frame(width: width, height: 660).environment(\.colorScheme, scheme))
                view.frame = NSRect(x: 0, y: 0, width: width, height: 660)
                let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                window.contentView = view // Hidden window supplies the real safe-area environment.
                try await Task.sleep(for: .milliseconds(200))
                view.layoutSubtreeIfNeeded()
                guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw ExternalAudioImportError.invalid }
                view.cacheDisplay(in: view.bounds, to: bitmap)
                guard let png = bitmap.representation(using: .png, properties: [:]) else { throw ExternalAudioImportError.invalid }
                try png.write(to: directory.appendingPathComponent("mac-\(Int(width))-\(scheme == .dark ? "dark" : "light").png"))
                precondition(!controller.committing && !controller.preparing)
                window.close()
                if FileManager.default.fileExists(atPath: copy.directory.path) { try? ExternalAudioImport.discard(copy) }
            }
        }
    }
}
