import Foundation

actor ReadingSyncTransport: MacCloudTransport {
    let envelope: CloudRecordingEnvelope
    var calls: [String] = []
    init(_ envelope: CloudRecordingEnvelope) { self.envelope = envelope }
    func count() -> Int { calls.count }
    func list() -> [CloudRecordingEnvelope] { calls.append("list"); return [envelope] }
    func delete(_ entry: RecordingDeletionEntry) { calls.append("delete") }
    func existingAudioDirectory(for envelope: CloudRecordingEnvelope) -> URL? { nil }
    func importOriginalAudio(for envelope: CloudRecordingEnvelope) throws -> URL { calls.append("audio"); throw URLError(.notConnectedToInternet) }
    func refinement(for id: UUID) -> CloudMacRefinement? { calls.append("refinement"); return nil }
    func save(refinement: CloudMacRefinement) { calls.append("save-refinement") }
    func save(speakerEdits: CloudMacSpeakerEdits) { calls.append("save-speakers") }
    func save(transcription: CloudMacTranscription) { calls.append("save-transcription") }
    func uploadCapture(_ envelope: CloudRecordingEnvelope, directory: URL) { calls.append("capture") }
}

@main struct MacReadingSearchSyncChecks {
    @MainActor static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("reading-checks-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let original = CloudTranscript(id: UUID(), languageIdentifier: "pt-BR", engine: "Fixture", engineVersion: "1",
            text: "Texto original preservado", segments: [.init(id: UUID(), startTime: 2, endTime: 10,
                text: "Texto original preservado", speakerID: nil, confidence: nil)])
        let item = CloudAnalysisItem(id: UUID(), kind: "actionItem", text: "Enviar orçamento", sourceTimestamp: 2, assignee: nil, dueDate: nil)
        let summary = CloudMeetingAnalysis(id: UUID(), summary: "Resumo original", items: [item])
        let envelope = CloudRecordingEnvelope(schemaVersion: 3, recordingID: UUID(), title: "Reunião", createdAt: .now,
            startedAt: nil, endedAt: nil, duration: 12, state: "saved", notes: "Nota", languageIdentifier: "pt-BR",
            captureSessionID: nil, audio: .init(format: "m4a", totalBytes: 4, duration: 12, checksum: nil, artifacts: []),
            transcript: original, speakers: nil, analysis: summary, analysisSourceTranscriptID: original.id)
        var checkpoint = MacTranscriptionCheckpoint(schemaVersion: 1, recordingID: envelope.id, transcriptID: UUID(),
            sourceAudio: envelope.audio, sourceTranscriptID: original.id, localeIdentifier: "pt-BR", engineVersion: "Fixture",
            duration: 12, chunks: [[.init(id: UUID(), startTime: 3, endTime: 11, text: "Somente no Mac: café especial",
                speakerID: nil, confidence: nil)]], isComplete: true)
        // Uma tentativa acima do limite não pode destruir o último progresso
        // legível. Usa armazenamento temporário, sem gravações pessoais.
        let capacityStore = MacTranscriptionStore(root: root.appendingPathComponent("capacity"))
        try await capacityStore.save(checkpoint)
        var oversized = checkpoint
        oversized.chunks = [[.init(id: UUID(), startTime: 3, endTime: 11,
            text: String(repeating: "A", count: MacTranscriptionStore.maximumCheckpointBytes),
            speakerID: nil, confidence: nil)]]
        do {
            try await capacityStore.save(oversized)
            preconditionFailure("Foi salvo um progresso que a leitura recusaria")
        } catch MacTranscriptionError.invalidCheckpoint {}
        let lastReadable = try await capacityStore.load(for: envelope)
        precondition(lastReadable == checkpoint)
        oversized.chunks = []
        let refinedAnalysis = CloudMeetingAnalysis(id: UUID(), summary: "Resumo refinado", items: [item])
        let refinement = CloudMacRefinement(schemaVersion: 1, id: UUID(), recordingID: envelope.id,
            sourceTranscriptID: original.id, createdAt: .now, profileRaw: "quality", analysis: refinedAnalysis, engineVersion: "Fixture")
        let choices = MacReadingPolicy.versions(envelope: envelope, checkpoint: checkpoint, refinement: refinement)
        precondition(choices.count == 3)
        let pendingHit = MacSearchMatch(field: "Transcrição do Mac", snippet: "café", version: .local,
            transcriptID: checkpoint.transcriptID, timestamp: 3)
        if case .waiting = MacSearchReadingResolution.resolve(pendingHit, versions: [], ready: false) {} else {
            preconditionFailure("Busca descartou ocorrência antes da validação")
        }
        if case .available(let found) = MacSearchReadingResolution.resolve(pendingHit, versions: choices, ready: true) {
            precondition(found.transcript.id == checkpoint.transcriptID)
        } else { preconditionFailure("Busca não retomou a versão após carregar") }
        if case .unavailable = MacSearchReadingResolution.resolve(pendingHit, versions: [], ready: true) {} else {
            preconditionFailure("Busca aceitou versão ausente após validar")
        }
        precondition(MacReadingPolicy.versions(envelope: envelope, checkpoint: checkpoint, refinement: refinement,
            shouldCancel: { true }).isEmpty)

        let local = choices.first { $0.id == .local }!
        precondition(MacReadingPolicy.resolve(local.selection, versions: choices)?.transcript.id == checkpoint.transcriptID)
        precondition(MacReadingPolicy.resolve(nil, versions: choices)?.id == .original)
        var delegated = envelope
        delegated.macWorkRequest = .init(id: UUID(), requestedAt: .now.addingTimeInterval(-7_200),
            fallbackAt: .now.addingTimeInterval(-5_400), profile: "quality", schedule: "automatic")
        precondition(MacReadingPolicy.prefersMac(delegated))
        precondition(!MacReadingPolicy.prefersMac(envelope))
        // A escolha antiga pelo original não esconde o resultado concluído do Mac.
        precondition(MacReadingPolicy.resolve(choices.first?.selection, versions: choices, preferMac: true)?.id == .local)
        let fallbackChoices = MacReadingPolicy.versions(envelope: delegated, checkpoint: nil, refinement: nil)
        precondition(MacReadingPolicy.resolve(nil, versions: fallbackChoices, preferMac: true)?.id == .original)
        var partial = checkpoint
        partial.isComplete = false
        precondition(!MacReadingPolicy.versions(envelope: delegated, checkpoint: partial, refinement: nil).contains { $0.id == .local })
        var wrongSource = checkpoint
        wrongSource = .init(schemaVersion: 1, recordingID: envelope.id, transcriptID: UUID(), sourceAudio: envelope.audio,
            sourceTranscriptID: UUID(), localeIdentifier: "pt-BR", engineVersion: "Fixture", duration: 12,
            chunks: checkpoint.chunks, isComplete: true)
        precondition(!MacReadingPolicy.versions(envelope: delegated, checkpoint: wrongSource, refinement: nil).contains { $0.id == .local })
        let cache = MacLibraryCache(root: root.appendingPathComponent("library"))
        try await cache.replace(envelopes: [envelope], refreshedAt: .now)
        try await cache.saveReadingSelection(local.selection, recordingID: envelope.id)
        let reopened = try await MacLibraryCache(root: root.appendingPathComponent("library")).load()
        precondition(reopened.readingSelections?[envelope.id.uuidString] == local.selection)
        let txt = MacMeetingExport.content(envelope: envelope, refinement: refinement, format: .plainText,
            localVersion: checkpoint, readingVersion: local)
        precondition(txt.contains("café especial") && !txt.contains(original.text))
        let json = MacMeetingExport.content(envelope: envelope, refinement: refinement, format: .json,
            localVersion: checkpoint, readingVersion: local)
        let fields = try JSONSerialization.jsonObject(with: Data(json.utf8)) as! [String: Any]
        precondition(fields["selectedSource"] as? String == "local" && fields["phoneTranscript"] != nil)
        precondition(fields["diarizationData"] == nil && fields["sourceAudio"] == nil)
        var changed = envelope
        changed.analysisSourceTranscriptID = UUID()
        let withoutRefinement = MacReadingPolicy.versions(envelope: changed, checkpoint: nil, refinement: nil)
        precondition(MacReadingPolicy.resolve(local.selection, versions: withoutRefinement)?.id == .original)
        let changedAudio = CloudAudioDescriptor(format: "m4a", totalBytes: 9, duration: 12, checksum: nil, artifacts: [])
        let badChoice = MacReadingSelection(source: .original, transcriptID: original.id, analysisID: summary.id, audio: changedAudio)
        precondition(MacReadingPolicy.resolve(badChoice, versions: choices)?.id == .original)

        let checkpointStore = MacTranscriptionStore(root: root.appendingPathComponent("checkpoints"))
        try await checkpointStore.save(checkpoint)
        let index = MacLibrarySearchIndex(store: checkpointStore)
        await index.rebuild(envelopes: [envelope], recent: [:])
        let match = MacSearchPolicy.match("CAFE", envelope: envelope, local: index.documents[envelope.id], refinement: refinement)
        precondition(match?.version == .local && match?.timestamp == 3 && match?.snippet.contains("café") == true)
        precondition(MacSearchPolicy.match("orçamento", envelope: envelope, local: nil, refinement: nil)?.timestamp == 2)
        precondition(MacSearchPolicy.match("refinado", envelope: envelope, local: nil, refinement: refinement)?.version == .refined)
        precondition(MacSearchPolicy.match("   ", envelope: envelope, local: nil, refinement: nil) == nil)
        checkpoint.isComplete = false
        try await checkpointStore.save(checkpoint)
        await index.rebuild(envelopes: [envelope], recent: [:])
        precondition(index.documents.isEmpty)
        checkpoint.isComplete = true
        try await checkpointStore.save(checkpoint)
        await index.rebuild(envelopes: [envelope], recent: [:], mayContinue: { false })
        precondition(index.documents.isEmpty && !index.isLoading)
        await index.rebuild(envelopes: [envelope], recent: [:])
        let checkpointURL = root.appendingPathComponent("checkpoints/\(envelope.id.uuidString.lowercased()).json")
        try Data("invalid".utf8).write(to: checkpointURL)
        await index.rebuild(envelopes: [envelope], recent: [:])
        precondition(index.unreadableIDs == [envelope.id] && index.documents.isEmpty)
        let invalidBytes = try Data(contentsOf: checkpointURL)
        precondition(invalidBytes == Data("invalid".utf8))
        try await checkpointStore.save(checkpoint)
        await index.rebuild(envelopes: [], recent: [:])
        precondition(index.documents.isEmpty)

        let transport = ReadingSyncTransport(envelope)
        let gate = MacCloudSyncGate(enabled: false)
        let gated = MacGatedCloudTransport(base: transport, gate: gate)
        do { _ = try await gated.list(); preconditionFailure() } catch MacSyncError.paused {}
        do { try await gated.save(refinement: refinement); preconditionFailure() } catch MacSyncError.paused {}
        do { try await gated.uploadCapture(envelope, directory: root); preconditionFailure() } catch MacSyncError.paused {}
        do { _ = try await gated.importOriginalAudio(for: envelope); preconditionFailure() } catch MacSyncError.paused {}
        do { _ = try await gated.refinement(for: envelope.id); preconditionFailure() } catch MacSyncError.paused {}
        let queuedVersion = CloudMacTranscription(schemaVersion: 2, recordingID: envelope.id, sourceTranscriptID: original.id,
            sourceAudio: envelope.audio, createdAt: .now, transcript: checkpoint.transcript)
        do { try await gated.save(transcription: queuedVersion); preconditionFailure() } catch MacSyncError.paused {}
        let edits = CloudMacSpeakerEdits(schemaVersion: 1, id: UUID(), recordingID: envelope.id,
            sourceTranscriptID: original.id, createdAt: .now, edits: [])
        do { try await gated.save(speakerEdits: edits); preconditionFailure() } catch MacSyncError.paused {}
        let deletion = RecordingDeletionEntry(recordingID: envelope.id, deletedAt: .now, artifactNames: [], localAudioPath: nil)
        do { try await gated.delete(deletion); preconditionFailure() } catch MacSyncError.paused {}
        do { _ = try await gated.librarySnapshot(); preconditionFailure() } catch MacSyncError.paused {}
        let countBefore = await transport.count()
        precondition(countBefore == 0)
        let model = CloudLibraryViewModel(importer: transport, cache: cache,
            transcriptionDelivery: MacTranscriptionDelivery(root: root.appendingPathComponent("deliveries")),
            deletionJournal: RecordingDeletionJournal(root: root.appendingPathComponent("deletions")),
            deletionPurger: MacRecordingDeletionPurger(root: root),
            localRecordingStore: MacLocalRecordingStore(root: root.appendingPathComponent("captures")), syncEnabled: false)
        await model.enableLocalRecordings()
        await model.refresh(userInitiated: true)
        let pausedCount = await transport.count()
        precondition(pausedCount == 0 && model.recordings.count == 1 && !model.syncEnabled)
        try await model.chooseReading(local.selection, recordingID: envelope.id, checkpoint: checkpoint)
        precondition(model.readingSelections[envelope.id] == local.selection)
        do { try await model.chooseReading(badChoice, recordingID: envelope.id, checkpoint: checkpoint); preconditionFailure() }
        catch MacLibraryCacheError.transcriptChanged {}
        try await model.chooseReading(nil, recordingID: envelope.id, checkpoint: checkpoint)
        precondition(model.readingSelections[envelope.id] == nil)
        let version = CloudMacTranscription(schemaVersion: 2, recordingID: envelope.id, sourceTranscriptID: original.id,
            sourceAudio: envelope.audio, createdAt: .now, transcript: checkpoint.transcript)
        _ = try await MacTranscriptionDelivery(root: root.appendingPathComponent("deliveries")).enqueue(version)
        await model.sendTranscription(checkpoint)
        let afterQueue = await transport.count()
        precondition(afterQueue == 0)
        model.setSyncEnabled(true, persist: false)
        await model.refresh()
        let resumedCount = await transport.count()
        precondition(resumedCount > 0 && model.syncEnabled)
        model.setSyncEnabled(false, persist: false)
        let beforeDelete = await transport.count()
        await model.deleteRecording(id: envelope.id)
        let afterDelete = await transport.count()
        precondition(model.recordings.isEmpty && model.pendingDeletionCount == 1 && beforeDelete == afterDelete)
        let persisted = try await cache.load()
        precondition(persisted.readingSelections?[envelope.id.uuidString] == nil)
        precondition(envelope.transcript?.id == original.id && envelope.analysis?.id == summary.id)
        print("PASS: escolha reversível/reabertura/fallback seguro, exportação escolhida, busca de checkpoint fechado/acentos/timestamp, pausa sem chamadas remotas, retomada de fila e exclusão offline. Sem CloudKit, IA ou áudio reais.")
    }
}
