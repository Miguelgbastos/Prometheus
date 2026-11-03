import AppKit
import Foundation
import SwiftUI
import UniformTypeIdentifiers

@MainActor enum MacLibraryBackup {
    static func inputs(library: CloudLibraryViewModel, transcription: MacTranscriptionCoordinator,
                       includeAudio: Bool) async throws -> [LibraryBackupInput] {
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
        var inputs: [LibraryBackupInput] = []
        for recording in library.recordings {
            try Task.checkCancellation()
            let envelope = library.presentationEnvelope(for: recording.envelope)
            let checkpoint = try await transcription.checkpointStore.load(for: envelope)
            var transcripts = envelope.transcript.map { [$0] } ?? []
            var analyses = envelope.analysis.map {
                [LibraryBackupDocument.Analysis(sourceTranscriptID: envelope.transcript?.id, createdAt: nil, engineVersion: nil, value: $0)]
            } ?? []
            if let refined = library.refinements[envelope.id] {
                if !analyses.contains(where: { $0.value.id == refined.analysis.id }) {
                    analyses.append(.init(sourceTranscriptID: refined.sourceTranscriptID, createdAt: refined.createdAt,
                        engineVersion: refined.engineVersion, value: refined.analysis))
                }
            }
            var speakers = envelope.speakers ?? []
            if let checkpoint {
                let transcript = MacDiarizationPresentation.transcript(in: checkpoint)
                if !transcripts.contains(where: { $0.id == transcript.id }) { transcripts.append(transcript) }
                if let analysis = checkpoint.analysis, !analyses.contains(where: { $0.value.id == analysis.id }) {
                    analyses.append(.init(sourceTranscriptID: transcript.id, createdAt: nil,
                        engineVersion: nil, value: analysis))
                }
                for id in MacDiarizationPresentation.speakerIDs(in: checkpoint) where !speakers.contains(where: { $0.id == id }) {
                    speakers.append(.init(id: id, displayName: checkpoint.speakerNames?[id] ?? "",
                        localLabel: MacDiarizationPresentation.name(for: id, in: checkpoint),
                        manuallyAdjusted: checkpoint.speakerNames?[id] != nil))
                }
            }
            let selected = MacReadingPolicy.resolve(library.readingSelections[envelope.id],
                versions: MacReadingPolicy.versions(envelope: envelope, checkpoint: checkpoint, refinement: library.refinement(for: envelope.id)),
                preferMac: MacReadingPolicy.prefersMac(envelope))
            var document = LibraryBackupDocument(recordingID: envelope.id, title: envelope.title, createdAt: envelope.createdAt,
                startedAt: envelope.startedAt, endedAt: envelope.endedAt, duration: envelope.duration,
                timeZoneIdentifier: envelope.timeZoneIdentifier, notes: envelope.notes, transcripts: transcripts,
                speakers: speakers, analyses: analyses, results: [],
                selectedTranscriptID: selected?.transcript.id,
                transcriptCompleteness: Dictionary(uniqueKeysWithValues: transcripts.map { ($0.id.uuidString, $0.id == checkpoint?.transcriptID ? checkpoint?.isComplete ?? false : true) }))
            if envelope.state == "restored", case let .imported(directory) = recording.state {
                document = try MacRestoreDocument.retainingHistory(document, directory: directory)
            }
            var audio: [LibraryBackupInput.Audio] = []
            if includeAudio {
                guard case let .imported(directory) = recording.state else { throw LibraryBackupError.audioUnavailable }
                let canonical = directory.resolvingSymlinksInPath()
                let importedRoot = support.appendingPathComponent("Prometheus/Imported", isDirectory: true).resolvingSymlinksInPath()
                let captureRoot = support.appendingPathComponent("Prometheus/Captures", isDirectory: true).resolvingSymlinksInPath()
                guard canonical.deletingLastPathComponent() == importedRoot || canonical.deletingLastPathComponent() == captureRoot else {
                    throw LibraryBackupError.unsafeFile
                }
                guard UUID(uuidString: canonical.lastPathComponent) == envelope.id else { throw LibraryBackupError.unsafeFile }
                audio += try LibraryBackupOriginals.collected(in: directory, allowedRoot: directory)
                audio += try LibraryBackupOriginals.collected(in: directory.appendingPathComponent("originals"),
                    allowedRoot: directory, archived: true)
                for artifact in envelope.audio.artifacts {
                    guard PortableZipWriter.validPath(artifact.remoteName) else { throw LibraryBackupError.unsafeFile }
                    audio.append(.init(relativeName: artifact.remoteName, source: directory.appendingPathComponent(artifact.remoteName),
                        allowedRoot: directory, checksum: artifact.checksum, expectedByteCount: artifact.byteCount))
                }
                if envelope.state == "restored" {
                    let parts = directory.appendingPathComponent("parts", isDirectory: true)
                    if FileManager.default.fileExists(atPath: parts.path) {
                        try MacRestoreDocument.checkDirectory(parts)
                        for name in try FileManager.default.contentsOfDirectory(atPath: parts.path) {
                            guard PortableZipWriter.validPath("parts/\(name)") else { throw LibraryBackupError.unsafeFile }
                            audio.append(.init(relativeName: "parts/\(name)", source: parts.appendingPathComponent(name), allowedRoot: directory))
                        }
                    }
                }
            }
            inputs.append(.init(document: document, audio: audio))
        }
        return inputs
    }
}

struct MacLibraryBackupView: View {
    @Environment(\.dismiss) private var dismiss
    let library: CloudLibraryViewModel
    let transcription: MacTranscriptionCoordinator
    let recording: MacRecordingController
    @State private var controller = LibraryBackupController()
    @State private var includeAudio = true
    @State private var saving = false
    @State private var message: String?

    var body: some View {
        Form {
            LibraryBackupSection(controller: controller, includeAudio: $includeAudio,
                recordingCount: library.recordings.count, captureActive: recording.hasSession,
                start: prepare, save: save)
            if let message { Section { Text(message).textSelection(.enabled) } }
        }
        .formStyle(.grouped)
        .frame(minWidth: 560, idealWidth: 640, minHeight: 540)
        .navigationTitle("Exportar biblioteca")
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Fechar") { dismiss() }.disabled(saving || controller.isPreparing) } }
        .interactiveDismissDisabled(saving || controller.isPreparing)
        .disabled(saving)
        .onChange(of: recording.hasSession) { _, active in if active { controller.cancel() } }
        .onDisappear { controller.cancel() }
    }
    private func prepare() {
        message = nil
        let audio = includeAudio
        controller.start(includeAudio: audio, sourceDevice: "Mac", captureIsActive: { recording.hasSession }) {
            try await MacLibraryBackup.inputs(library: library, transcription: transcription, includeAudio: audio)
        }
    }
    private func save(_ url: URL) {
        let panel = NSSavePanel()
        panel.title = "Salvar backup do Prometheus"
        panel.message = "Escolha um novo arquivo. A cópia contém dados privados e não é protegida por senha."
        panel.nameFieldStringValue = url.lastPathComponent
        panel.allowedContentTypes = [.zip]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        saving = true; message = nil
        Task {
            let scoped = destination.startAccessingSecurityScopedResource()
            defer { if scoped { destination.stopAccessingSecurityScopedResource() }; saving = false }
            do {
                try await Task.detached(priority: .utility) {
                    // copyItem recusa sobrescrita, inclusive do próprio ZIP.
                    try FileManager.default.copyItem(at: url, to: destination)
                }.value
                message = "Backup salvo no destino escolhido."
            } catch { message = "Não foi possível salvar a cópia. Escolha um arquivo novo. \(error.localizedDescription)" }
        }
    }
}
