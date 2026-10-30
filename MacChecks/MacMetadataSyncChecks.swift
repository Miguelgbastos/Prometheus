import CloudKit
import Foundation

actor MetadataMacTransport: MacCloudTransport {
    let envelope: CloudRecordingEnvelope
    let service: CloudMeetingMetadataStore
    private var exchanges = 0
    init(_ envelope: CloudRecordingEnvelope, database: MetadataTestDatabase) {
        self.envelope = envelope; service = CloudMeetingMetadataStore(store: database)
    }
    func count() -> Int { exchanges }
    func exchangeMeetingMetadata(_ id: UUID, local: MeetingMetadataValues, state: MeetingMetadataState?, baseline: MeetingMetadataValues) async throws -> MeetingMetadataExchange? {
        exchanges += 1
        return try await service.exchange(recordingID: id, local: local, state: state, initialBaseline: baseline)
    }
    func list() -> [CloudRecordingEnvelope] { [envelope] }
    func delete(_ entry: RecordingDeletionEntry) {}
    func existingAudioDirectory(for envelope: CloudRecordingEnvelope) -> URL? { nil }
    func importOriginalAudio(for envelope: CloudRecordingEnvelope) throws -> URL { throw URLError(.notConnectedToInternet) }
    func refinement(for id: UUID) -> CloudMacRefinement? { nil }
    func save(refinement: CloudMacRefinement) {}
    func save(speakerEdits: CloudMacSpeakerEdits) {}
    func save(transcription: CloudMacTranscription) {}
}

@main struct MacMetadataSyncChecks {
    @MainActor static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("metadata-check-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let base = MetadataTestFixture.original
        let envelope = CloudRecordingEnvelope(schemaVersion: 3, recordingID: UUID(), title: base.title, createdAt: .now,
            startedAt: nil, endedAt: nil, duration: 12, state: "saved", notes: base.notes, languageIdentifier: "pt-BR",
            captureSessionID: nil, audio: .init(format: "m4a", totalBytes: 4, duration: 12, checksum: nil, artifacts: []),
            transcript: nil, speakers: nil, analysis: nil)
        let db = MetadataTestDatabase(); await db.install(try MetadataTestFixture.parent(envelope.id))
        let transport = MetadataMacTransport(envelope, database: db)
        let cacheRoot = root.appendingPathComponent("cache")
        let cache = MacLibraryCache(root: cacheRoot)
        let library = CloudLibraryViewModel(importer: transport, cache: cache,
            transcriptionDelivery: MacTranscriptionDelivery(root: root.appendingPathComponent("delivery")),
            deletionJournal: RecordingDeletionJournal(root: root.appendingPathComponent("deletions")),
            deletionPurger: MacRecordingDeletionPurger(root: root),
            localRecordingStore: MacLocalRecordingStore(root: root.appendingPathComponent("captures")))
        await library.refresh()
        let initial = library.metadataStates[envelope.id]!
        var phone = base; phone.notes = "Notas do iPhone"
        _ = try await transport.service.exchange(recordingID: envelope.id, local: phone, state: initial)
        await library.syncMeetingMetadata(envelope.id)
        precondition(library.presentationEnvelope(for: envelope).notes == phone.notes)
        let metadata = MacMeetingMetadata(title: "Título do Mac", notes: phone.notes)
        // O editor tinha as notas antigas abertas: salvar só o título não as regride.
        try await library.saveMetadata(.init(title: metadata.title, notes: base.notes), recordingID: envelope.id,
            editorBaseline: .init(title: base.title, notes: base.notes))
        await library.syncMeetingMetadata(envelope.id)
        precondition(library.presentationEnvelope(for: envelope).title == metadata.title)
        precondition(library.presentationEnvelope(for: envelope).notes == phone.notes)
        let confirmed = library.metadataStates[envelope.id]!
        // Duas edições do mesmo campo offline: ambas sobrevivem e a escolha é persistida.
        library.setSyncEnabled(false, persist: false)
        let beforePaused = await transport.count()
        try await library.saveMetadata(.init(title: "Local offline", notes: phone.notes), recordingID: envelope.id, editorBaseline: metadata)
        await library.syncMeetingMetadata(envelope.id)
        let afterPaused = await transport.count()
        precondition(beforePaused == afterPaused)
        var remote = confirmed.baseline; remote.title = "Remoto offline"
        let remoteSaved = try await transport.service.exchange(recordingID: envelope.id, local: remote, state: confirmed)
        library.setSyncEnabled(true, persist: false)
        await library.syncMeetingMetadata(envelope.id)
        let conflict = library.metadataStates[envelope.id]!.conflicts["title"]!
        precondition(library.presentationEnvelope(for: envelope).title == "Local offline" && conflict.remoteValue == remote.title)
        let reopened = try await MacLibraryCache(root: cacheRoot).load()
        precondition(reopened.metadataStates?[envelope.id.uuidString]?.conflicts["title"] == conflict)
        precondition(reopened.localMetadata?[envelope.id.uuidString]?.title == "Local offline")
        do { try await library.resolveMeetingMetadata(.title, keepLocal: false, expectedRemoteVersion: UUID(), recordingID: envelope.id); preconditionFailure() }
        catch MeetingMetadataError.conflict {}
        try await library.resolveMeetingMetadata(.title, keepLocal: true, expectedRemoteVersion: conflict.remoteVersion, recordingID: envelope.id)
        await library.syncMeetingMetadata(envelope.id)
        precondition(library.metadataStates[envelope.id]?.conflicts.isEmpty == true)
        let final = try await transport.service.exchange(recordingID: envelope.id, local: remote, state: remoteSaved!.state)
        precondition(final?.local.title == "Local offline")
        // Escrita do cache durante uma resposta de rede: preservar edição mais nova.
        let state = library.metadataStates[envelope.id]!
        let now = library.presentationEnvelope(for: envelope)
        let expected = MacMeetingMetadata(title: now.title, notes: now.notes)
        try await cache.saveMetadata(.init(title: now.title, notes: "Digitado depois"), recordingID: envelope.id)
        let committed = try await cache.saveSyncedMetadata(.init(title: "Título recebido", notes: "Resposta antiga"), state: state,
            recordingID: envelope.id, expectedLocal: expected, expectedState: state)
        precondition(committed.title == "Título recebido" && committed.notes == "Digitado depois")
        do {
            _ = try await cache.saveEditedMetadata(.init(title: "Outro editor", notes: committed.notes), recordingID: envelope.id, baseline: expected)
            preconditionFailure()
        } catch MeetingMetadataError.conflict {}
        do {
            _ = try await cache.saveSyncedMetadata(expected, state: state, recordingID: envelope.id, expectedLocal: expected, expectedState: nil)
            preconditionFailure()
        } catch MeetingMetadataError.conflict {}
        let storedParent = try await db.record(CloudRecordingDeletionTransport.parentID(envelope.id))
        precondition(storedParent["unchangedAudio"] as? Data == Data([1, 2, 3]))
        try await cache.remove(recordingIDs: [envelope.id])
        let removed = try await cache.load()
        precondition(removed.metadataStates?[envelope.id.uuidString] == nil && removed.localMetadata?[envelope.id.uuidString] == nil)
        print("PASS: metadados iPhone↔Mac simulados; campos independentes, conflito persistido e escolha explícita, editor aberto, cache concorrente, sync pausado e exclusão. Sem áudio, IA ou iCloud reais.")
    }
}
