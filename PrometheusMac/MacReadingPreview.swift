#if DEBUG
import Foundation

/// Janela de validação com estado totalmente isolado em /tmp. Não grava,
/// não acessa CloudKit e não adota a fixture na biblioteca da pessoa.
@MainActor final class MacReadingPreview {
    let library: CloudLibraryViewModel
    let transcription: MacTranscriptionCoordinator
    let recording: MacRecordingController
    private let cache: MacLibraryCache
    private let store: MacTranscriptionStore
    private let envelope: CloudRecordingEnvelope
    private let checkpoint: MacTranscriptionCheckpoint

    init() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Prometheus-ReadingPreview-\(UUID())")
        let original = CloudTranscript(id: UUID(), languageIdentifier: "pt-BR", engine: "Fixture", engineVersion: "1",
            text: "A equipe discutiu o lançamento. Precisamos revisar a proposta.", segments: [.init(id: UUID(), startTime: 1, endTime: 30,
                text: "A equipe discutiu o lançamento. Precisamos revisar a proposta.", speakerID: nil, confidence: nil)])
        let analysis = CloudMeetingAnalysis(id: UUID(), summary: "Revisar a proposta antes do lançamento.", items: [
            .init(id: UUID(), kind: "actionItem", text: "Revisar a proposta", sourceTimestamp: 1, assignee: nil, dueDate: nil)])
        var fixture = CloudRecordingEnvelope(schemaVersion: 3, recordingID: UUID(), title: "Demonstração — escolha e busca",
            createdAt: .now, startedAt: nil, endedAt: nil, duration: 40, state: "saved", notes: "Dados sintéticos, sem áudio ou nuvem.",
            languageIdentifier: "pt-BR", captureSessionID: nil,
            audio: .init(format: "m4a", totalBytes: 4, duration: 40, checksum: nil, artifacts: []), transcript: original,
            speakers: nil, analysis: analysis, analysisSourceTranscriptID: original.id)
        if ProcessInfo.processInfo.arguments.contains("-previewPreferMac") {
            fixture.macWorkRequest = .init(id: UUID(), requestedAt: .now.addingTimeInterval(-7_200),
                fallbackAt: .now.addingTimeInterval(-5_400), profile: "balanced", schedule: "automatic")
        }
        envelope = fixture
        checkpoint = MacTranscriptionCheckpoint(schemaVersion: 1, recordingID: envelope.id, transcriptID: UUID(),
            sourceAudio: envelope.audio, sourceTranscriptID: original.id, localeIdentifier: "pt-BR", engineVersion: "Fixture",
            duration: 40, chunks: [[.init(id: UUID(), startTime: 8, endTime: 36,
                text: "Na versão do Mac também discutimos café especial e os próximos passos.", speakerID: nil, confidence: nil)]], isComplete: true)
        cache = MacLibraryCache(root: root.appendingPathComponent("Library"))
        store = MacTranscriptionStore(root: root.appendingPathComponent("Transcriptions"))
        let captures = MacLocalRecordingStore(root: root.appendingPathComponent("Captures"))
        library = CloudLibraryViewModel(importer: MacReadingPreviewTransport(), cache: cache,
            transcriptionDelivery: MacTranscriptionDelivery(root: root.appendingPathComponent("Delivery")),
            deletionJournal: RecordingDeletionJournal(root: root.appendingPathComponent("Deletions")),
            deletionPurger: MacRecordingDeletionPurger(root: root), localRecordingStore: captures, syncEnabled: false)
        transcription = MacTranscriptionCoordinator(store: store)
        recording = MacRecordingController(store: captures, permission: { false })
    }
    func prepare() async throws {
        try await cache.replace(envelopes: [envelope], refreshedAt: .now)
        if ProcessInfo.processInfo.arguments.contains("-previewMetadataConflict") {
            let original = MeetingMetadataValues(title: envelope.title, notes: envelope.notes)
            var state = MeetingMetadataState(baseline: original)
            state.conflicts["title"] = .init(remoteValue: "Planejamento — título do iPhone", remoteVersion: UUID())
            state.conflicts["notes"] = .init(remoteValue: String(repeating: "Nota editada no iPhone para comparação. ", count: 30), remoteVersion: UUID())
            _ = try await cache.saveSyncedMetadata(.init(title: "Planejamento — título do Mac", notes: String(repeating: "Nota editada no Mac para comparação. ", count: 30)),
                state: state, recordingID: envelope.id, expectedLocal: .init(title: original.title, notes: original.notes), expectedState: nil)
        }
        try await store.save(checkpoint)
        // Disponibiliza o snapshot local sem executar transcrição ou análise.
        await transcription.load(envelope)
    }
}

nonisolated private struct MacReadingPreviewTransport: MacCloudTransport {
    func list() throws -> [CloudRecordingEnvelope] { throw MacSyncError.paused }
    func delete(_ entry: RecordingDeletionEntry) throws { throw MacSyncError.paused }
    func existingAudioDirectory(for envelope: CloudRecordingEnvelope) -> URL? { nil }
    func importOriginalAudio(for envelope: CloudRecordingEnvelope) throws -> URL { throw MacSyncError.paused }
    func refinement(for id: UUID) throws -> CloudMacRefinement? { throw MacSyncError.paused }
    func save(refinement: CloudMacRefinement) throws { throw MacSyncError.paused }
    func save(speakerEdits: CloudMacSpeakerEdits) throws { throw MacSyncError.paused }
    func save(transcription: CloudMacTranscription) throws { throw MacSyncError.paused }
}
#endif
