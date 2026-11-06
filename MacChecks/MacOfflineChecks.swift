import Foundation

/// Executável de regressão isolado: usa dados sintéticos e um transporte falso.
/// Não consulta iCloud, não executa IA e não acessa a biblioteca da pessoa.
actor OfflineTransport: MacCloudTransport {
    private var online = false
    private var envelopes: [CloudRecordingEnvelope]
    private var uploads: [UUID] = []
    private var transcriptionUploads: [UUID] = []
    private var localAudio: URL?
    private var holdImport = false
    private var heldImport: CheckedContinuation<URL, Error>?
    private var importWaiter: CheckedContinuation<Void, Never>?
    private var deletedIDs = Set<UUID>()
    private var deletionRequests = Set<UUID>()
    private var lateArtifacts = Set<UUID>()
    private var deletionRequestCounts = [UUID: Int]()
    private var remoteRefinement: CloudMacRefinement?
    func setRefinement(_ value: CloudMacRefinement?) { remoteRefinement = value }
    func requestedDeletions() -> Set<UUID> { deletionRequests }
    func deletionCount(_ id: UUID) -> Int { deletionRequestCounts[id, default: 0] }
    func addLateArtifact(_ id: UUID) { lateArtifacts.insert(id) }
    func hasLateArtifact(_ id: UUID) -> Bool { lateArtifacts.contains(id) }
    func delete(_ entry: RecordingDeletionEntry) throws {
        guard online else { throw URLError(.notConnectedToInternet) }
        deletionRequests.insert(entry.recordingID)
        deletionRequestCounts[entry.recordingID, default: 0] += 1
        lateArtifacts.remove(entry.recordingID)
        deletedIDs.insert(entry.recordingID)
        envelopes.removeAll { $0.id == entry.recordingID }
    }
    func setDeletedIDs(_ ids: Set<UUID>) { deletedIDs = ids }
    func librarySnapshot() throws -> MacRemoteLibrarySnapshot {
        MacRemoteLibrarySnapshot(envelopes: try list(), deletedIDs: deletedIDs)
    }

    init(envelopes: [CloudRecordingEnvelope]) { self.envelopes = envelopes }
    func setOnline(_ value: Bool) { online = value }
    func setEnvelopes(_ value: [CloudRecordingEnvelope]) { envelopes = value }
    func uploadedIDs() -> [UUID] { uploads }
    func uploadedTranscriptions() -> [UUID] { transcriptionUploads }
    func setLocalAudio(_ value: URL?) { localAudio = value }
    func holdNextImport() { holdImport = true }
    func waitForHeldImport() async {
        if heldImport != nil { return }
        await withCheckedContinuation { importWaiter = $0 }
    }
    func completeHeldImport(_ url: URL) {
        heldImport?.resume(returning: url)
        heldImport = nil
    }
    func list() throws -> [CloudRecordingEnvelope] {
        guard online else { throw URLError(.notConnectedToInternet) }
        return envelopes
    }
    func importOriginalAudio(for envelope: CloudRecordingEnvelope) async throws -> URL {
        guard online else { throw URLError(.notConnectedToInternet) }
        if holdImport {
            holdImport = false
            return try await withCheckedThrowingContinuation {
                heldImport = $0
                importWaiter?.resume()
                importWaiter = nil
            }
        }
        if let localAudio { return localAudio }
        throw URLError(.notConnectedToInternet)
    }
    func existingAudioDirectory(for envelope: CloudRecordingEnvelope) -> URL? { localAudio }
    func save(refinement: CloudMacRefinement) throws {
        guard online else { throw URLError(.notConnectedToInternet) }
        uploads.append(refinement.id)
    }
    func refinement(for recordingID: UUID) throws -> CloudMacRefinement? {
        guard online else { throw URLError(.notConnectedToInternet) }
        return remoteRefinement
    }
    func save(speakerEdits: CloudMacSpeakerEdits) throws { throw URLError(.notConnectedToInternet) }
    func save(transcription: CloudMacTranscription) throws {
        guard online else { throw URLError(.notConnectedToInternet) }
        transcriptionUploads.append(transcription.id)
    }
}

@main
struct MacOfflineChecks {
    @MainActor static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("prometheus-offline-checks-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let envelope = fixture()
        let result = refinement(for: envelope)
        let cacheRoot = root.appendingPathComponent("library")
        let cache = MacLibraryCache(root: cacheRoot)
        try await cache.replace(envelopes: [envelope], refreshedAt: Date(timeIntervalSince1970: 1_000))
        try await cache.save(refinement: result, needsUpload: true)

        let afterRestart = try await MacLibraryCache(root: cacheRoot).load()
        precondition(afterRestart.envelopes == [envelope])
        precondition(afterRestart.refinements.first?.refinement.id == result.id)
        precondition(afterRestart.refinements.first?.needsUpload == true)

        let transport = OfflineTransport(envelopes: [envelope])
        let model = CloudLibraryViewModel(importer: transport, cache: MacLibraryCache(root: cacheRoot),
            transcriptionDelivery: MacTranscriptionDelivery(root: root.appendingPathComponent("empty-delivery")))
        await model.refresh()
        precondition(model.recordings.map(\.id) == [envelope.recordingID])
        precondition(model.syncWarning != nil)
        precondition(model.errorMessage == nil) // sem alertas a cada atualização automática
        precondition(model.isRefinementPendingUpload(for: envelope.recordingID))
        await model.loadRefinement(for: envelope.recordingID)
        precondition(model.refinement(for: envelope.recordingID)?.id == result.id)

        await transport.setOnline(true)
        await model.refresh()
        precondition(model.syncWarning == nil)
        precondition(!model.isRefinementPendingUpload(for: envelope.recordingID))
        let uploads = await transport.uploadedIDs()
        precondition(uploads == [result.id])
        await model.refresh()
        let repeatedUploads = await transport.uploadedIDs()
        precondition(repeatedUploads == [result.id])
        let uploadedDisk = try await MacLibraryCache(root: cacheRoot).load()
        precondition(uploadedDisk.refinements.first?.needsUpload == false)

        // Uma confirmação antiga não pode limpar a fila do refinamento novo.
        let newer = refinement(for: envelope)
        let acknowledgements = MacLibraryCache(root: root.appendingPathComponent("acknowledgements"))
        try await acknowledgements.replace(envelopes: [envelope], refreshedAt: .now)
        try await acknowledgements.save(refinement: result, needsUpload: true)
        try await acknowledgements.save(refinement: newer, needsUpload: true)
        try await acknowledgements.markUploaded(recordingID: envelope.recordingID, refinementID: result.id)
        let lateAck = try await acknowledgements.load()
        precondition(lateAck.refinements.first?.refinement.id == newer.id && lateAck.refinements.first?.needsUpload == true)

        // Refinamentos inválidos não substituem o cache correto nem entram na
        // fila; uma resposta remota antiga também não regride a versão exibida.
        let invalidAnalysis = CloudMeetingAnalysis(id: UUID(), summary: "Resumo inválido", items: [
            .init(id: UUID(), kind: "actionItem", text: "Sem evidência", sourceTimestamp: 9, assignee: nil, dueDate: nil)
        ])
        let invalid = CloudMacRefinement(schemaVersion: 1, id: UUID(), recordingID: envelope.id,
            sourceTranscriptID: envelope.transcript!.id, createdAt: Date(timeIntervalSince1970: 300),
            profileRaw: "balanced", analysis: invalidAnalysis, engineVersion: "fixture")
        do {
            try await cache.save(refinement: invalid, needsUpload: true)
            preconditionFailure("Cache aceitou análise sem evidência")
        } catch MacLibraryCacheError.invalidRefinement { }
        let afterInvalid = try await MacLibraryCache(root: cacheRoot).load()
        precondition(afterInvalid.refinements.first?.refinement.id == result.id)
        precondition(afterInvalid.refinements.first?.needsUpload == false)
        await transport.setRefinement(invalid)
        await model.loadRefinement(for: envelope.id)
        precondition(model.refinement(for: envelope.id)?.id == result.id)
        let olderRefinement = CloudMacRefinement(schemaVersion: 1, id: UUID(), recordingID: envelope.id,
            sourceTranscriptID: envelope.transcript!.id, createdAt: Date(timeIntervalSince1970: 150),
            profileRaw: "balanced", analysis: result.analysis, engineVersion: "fixture")
        await transport.setRefinement(olderRefinement)
        await model.loadRefinement(for: envelope.id)
        precondition(model.refinement(for: envelope.id)?.id == result.id)
        await transport.setRefinement(nil)

        // Outra transcrição invalida o envio antigo antes de qualquer publicação.
        let changed = fixture(recordingID: envelope.recordingID)
        let staleRoot = root.appendingPathComponent("stale")
        let staleCache = MacLibraryCache(root: staleRoot)
        try await staleCache.replace(envelopes: [envelope], refreshedAt: .now)
        try await staleCache.save(refinement: result, needsUpload: true)
        let changedTransport = OfflineTransport(envelopes: [changed])
        await changedTransport.setOnline(true)
        let changedModel = CloudLibraryViewModel(importer: changedTransport, cache: staleCache,
            transcriptionDelivery: MacTranscriptionDelivery(root: root.appendingPathComponent("stale-empty-delivery")))
        await changedModel.refresh()
        let staleUploads = await changedTransport.uploadedIDs()
        precondition(staleUploads.isEmpty)
        precondition(changedModel.refinement(for: envelope.recordingID) == nil)
        precondition(changedModel.pendingRefinementIDs.isEmpty)
        let staleDisk = try await MacLibraryCache(root: staleRoot).load()
        precondition(staleDisk.refinements.isEmpty)

        // Transcrição alternativa: fila sobrevive ao reinício e não executa IA.
        let deliveryRoot = root.appendingPathComponent("transcription-delivery")
        let delivery = MacTranscriptionDelivery(root: deliveryRoot)
        let checkpoint = MacTranscriptionCheckpoint(schemaVersion: 1, recordingID: envelope.id,
            transcriptID: UUID(), sourceAudio: envelope.audio, sourceTranscriptID: envelope.transcript?.id,
            localeIdentifier: "pt-BR", engineVersion: "fixture", duration: 10,
            chunks: [[.init(id: UUID(), startTime: 1, endTime: 5, text: "Versão alternativa", speakerID: nil, confidence: nil)]], isComplete: true)
        await transport.setOnline(false)
        let deliveryModel = CloudLibraryViewModel(importer: transport, cache: MacLibraryCache(root: cacheRoot),
            transcriptionDelivery: delivery)
        await deliveryModel.refresh()
        await deliveryModel.sendTranscription(checkpoint)
        let pendingTranscriptions = try await MacTranscriptionDelivery(root: deliveryRoot).entries()
        precondition(pendingTranscriptions.count == 1 && pendingTranscriptions[0].needsUpload)
        precondition(pendingTranscriptions[0].version.id == checkpoint.transcriptID)
        await transport.setOnline(true)
        let restartedDeliveryModel = CloudLibraryViewModel(importer: transport, cache: MacLibraryCache(root: cacheRoot),
            transcriptionDelivery: MacTranscriptionDelivery(root: deliveryRoot))
        await restartedDeliveryModel.refresh()
        await restartedDeliveryModel.refresh()
        let transcriptionUploads = await transport.uploadedTranscriptions()
        precondition(transcriptionUploads == [checkpoint.transcriptID])
        let sent = try await delivery.entries()
        precondition(!sent[0].needsUpload)
        await restartedDeliveryModel.sendTranscription(checkpoint)
        let uploadsAfterRepeatedClick = await transport.uploadedTranscriptions()
        precondition(uploadsAfterRepeatedClick == [checkpoint.transcriptID])

        // Uma análise nova da MESMA transcrição forma uma revisão própria.
        let plain = pendingTranscriptions[0].version
        let analyzed = CloudMacTranscription(schemaVersion: 2, recordingID: plain.recordingID,
            sourceTranscriptID: plain.sourceTranscriptID, sourceAudio: plain.sourceAudio,
            createdAt: .now, transcript: plain.transcript,
            analysis: .init(id: UUID(), summary: "Resumo da versão do Mac", items: []))
        precondition(analyzed.id == plain.id && analyzed.revisionID != plain.revisionID)
        let requiresUpload = try await delivery.enqueue(analyzed)
        precondition(requiresUpload)
        try await delivery.acknowledge(plain)
        let analysisPending = try await delivery.entries()
        precondition(analysisPending[0].needsUpload)
        precondition(analysisPending[0].version.analysis?.id == analyzed.analysis?.id)
        try await delivery.acknowledge(analyzed)
        let analysisSent = try await delivery.entries()
        precondition(!analysisSent[0].needsUpload)

        // Confirmação velha nunca limpa um resultado novo da fila.
        let old = pendingTranscriptions[0].version
        let new = CloudMacTranscription(schemaVersion: 1, recordingID: envelope.id,
            sourceTranscriptID: envelope.transcript?.id, sourceAudio: envelope.audio, createdAt: .now,
            transcript: .init(id: UUID(), languageIdentifier: "pt-BR", engine: "fixture", engineVersion: "1",
                text: old.transcript.text, segments: old.transcript.segments))
        try await delivery.enqueue(new)
        try await delivery.acknowledge(old)
        let lateTranscriptionAck = try await delivery.entries()
        precondition(lateTranscriptionAck[0].needsUpload && lateTranscriptionAck[0].version.id == new.id)
        await transport.setEnvelopes([changed])
        await restartedDeliveryModel.refresh()
        let rejectedUploads = await transport.uploadedTranscriptions()
        precondition(rejectedUploads == [checkpoint.transcriptID])
        let truncatedQueue = deliveryRoot.appendingPathComponent("truncated.json")
        let truncatedBytes = Data("{truncated".utf8)
        try truncatedBytes.write(to: truncatedQueue)
        let validEntries = try await delivery.entries()
        let hasUnreadable = await delivery.hasUnreadableEntries
        precondition(validEntries.count == 1 && hasUnreadable)
        let preservedQueueBytes = try Data(contentsOf: truncatedQueue)
        precondition(preservedQueueBytes == truncatedBytes)

        // Uma versão futura permanece intacta, inclusive ao tentar sobrescrevê-la.
        let futureRoot = root.appendingPathComponent("future")
        try FileManager.default.createDirectory(at: futureRoot, withIntermediateDirectories: true)
        var future = MacLibrarySnapshot()
        future.schemaVersion = 99
        let futureBytes = try JSONEncoder.prometheusCloudEncoder.encode(future)
        let futureURL = futureRoot.appendingPathComponent("library-v1.json")
        try futureBytes.write(to: futureURL)
        do {
            try await MacLibraryCache(root: futureRoot).replace(envelopes: [envelope], refreshedAt: .now)
            preconditionFailure("Uma versão futura foi sobrescrita")
        } catch MacLibraryCacheError.unsupportedVersion {}
        let futureAfterAttempt = try Data(contentsOf: futureURL)
        precondition(futureAfterAttempt == futureBytes)

        // Arquivo truncado é preservado e permite reconstrução pelo iCloud.
        let brokenRoot = root.appendingPathComponent("broken")
        try FileManager.default.createDirectory(at: brokenRoot, withIntermediateDirectories: true)
        let brokenBytes = Data("{truncated".utf8)
        try brokenBytes.write(to: brokenRoot.appendingPathComponent("library-v1.json"))
        let brokenCache = MacLibraryCache(root: brokenRoot)
        do {
            _ = try await brokenCache.load()
            preconditionFailure("O arquivo inválido foi aceito")
        } catch MacLibraryCacheError.recoveredUnreadableCache {}
        try await brokenCache.replace(envelopes: [envelope], refreshedAt: .now)
        let preservedFiles = try FileManager.default.contentsOfDirectory(at: brokenRoot, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("library-unreadable-") }
        precondition(preservedFiles.count == 1)
        let preservedBytes = try Data(contentsOf: preservedFiles[0])
        precondition(preservedBytes == brokenBytes)
        let recovered = try await MacLibraryCache(root: brokenRoot).load()
        precondition(recovered.envelopes == [envelope])

        // Uma cópia invalidada pelo verificador não pode herdar o estado
        // .imported antigo no final da atualização da biblioteca.
        let audioTransport = OfflineTransport(envelopes: [envelope])
        await audioTransport.setOnline(true)
        await audioTransport.setLocalAudio(root)
        let audioModel = CloudLibraryViewModel(importer: audioTransport,
            cache: MacLibraryCache(root: root.appendingPathComponent("audio-library")),
            transcriptionDelivery: MacTranscriptionDelivery(root: root.appendingPathComponent("audio-delivery")))
        await audioModel.refresh()
        precondition(audioModel.recordings[0].state == .imported(root))
        await audioTransport.setLocalAudio(nil)
        await audioModel.refresh()
        precondition(audioModel.recordings[0].state == .available)

        // Metadados de áudio mudaram enquanto o download estava suspenso.
        // Sua conclusão antiga não pode tornar a origem nova reproduzível.
        await audioTransport.holdNextImport()
        let downloading = Task { await audioModel.importAudio(for: envelope.id) }
        await audioTransport.waitForHeldImport()
        let changedAudio = CloudAudioDescriptor(format: "m4a", totalBytes: 1, duration: 10, checksum: nil,
            artifacts: [.init(remoteName: "audio.m4a", checksum: nil, byteCount: 1)])
        await audioTransport.setEnvelopes([fixture(recordingID: envelope.id, audio: changedAudio)])
        await audioModel.refresh()
        await audioTransport.completeHeldImport(root)
        await downloading.value
        precondition(audioModel.recordings[0].state == .available)

        // Somente UUIDs com lápide autorizam remover cópias locais.
        let deleted = fixture()
        let retained = fixture()
        let deletionRoot = root.appendingPathComponent("deletion-sandbox", isDirectory: true)
        let journalRoot = deletionRoot.appendingPathComponent("Deletions", isDirectory: true)
        let deletedFolder = deletionRoot.appendingPathComponent("Imported/\(deleted.id.uuidString.lowercased())", isDirectory: true)
        let retainedFolder = deletionRoot.appendingPathComponent("Imported/\(retained.id.uuidString.lowercased())", isDirectory: true)
        for folder in [deletedFolder, retainedFolder] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data([1, 2, 3]).write(to: folder.appendingPathComponent("audio.m4a"))
        }
        for folder in ["Transcriptions", "TranscriptionDelivery"] {
            let directory = deletionRoot.appendingPathComponent(folder, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data([4]).write(to: directory.appendingPathComponent("\(deleted.id.uuidString.lowercased()).json"))
        }
        let deleteTransport = OfflineTransport(envelopes: [deleted, retained])
        await deleteTransport.setOnline(true)
        let deleteCache = MacLibraryCache(root: deletionRoot.appendingPathComponent("Library"))
        let deleteModel = CloudLibraryViewModel(importer: deleteTransport, cache: deleteCache,
            transcriptionDelivery: MacTranscriptionDelivery(root: root.appendingPathComponent("delete-empty-delivery")),
            deletionJournal: RecordingDeletionJournal(root: journalRoot),
            deletionPurger: MacRecordingDeletionPurger(root: deletionRoot))
        await deleteModel.refresh()
        precondition(deleteModel.recordings.count == 2)
        await deleteTransport.holdNextImport()
        let lateDeletedDownload = Task { await deleteModel.importAudio(for: deleted.id) }
        await deleteTransport.waitForHeldImport()
        await deleteTransport.setEnvelopes([])
        await deleteModel.refresh()
        precondition(FileManager.default.fileExists(atPath: deletedFolder.path)) // ausência NÃO autoriza apagar áudio
        await deleteTransport.setEnvelopes([deleted, retained])
        await deleteTransport.setDeletedIDs([deleted.id]) // envelope atrasado junto com lápide
        await deleteModel.refresh()
        precondition(deleteModel.recordings.map(\.id) == [retained.id])
        precondition(!FileManager.default.fileExists(atPath: deletedFolder.path))
        precondition(FileManager.default.fileExists(atPath: retainedFolder.path))
        // O download antigo termina depois da limpeza. A conclusão não pode
        // recriar a reunião nem deixar uma cópia tardia no disco.
        try FileManager.default.createDirectory(at: deletedFolder, withIntermediateDirectories: true)
        try Data([7, 8]).write(to: deletedFolder.appendingPathComponent("late.m4a"))
        await deleteTransport.completeHeldImport(deletedFolder)
        await lateDeletedDownload.value
        precondition(!FileManager.default.fileExists(atPath: deletedFolder.path))
        precondition(deleteModel.recordings.map(\.id) == [retained.id])
        for folder in ["Transcriptions", "TranscriptionDelivery"] {
            precondition(!FileManager.default.fileExists(atPath: deletionRoot.appendingPathComponent("\(folder)/\(deleted.id.uuidString.lowercased()).json").path))
        }
        let deleteSnapshot = try await deleteCache.load()
        precondition(deleteSnapshot.envelopes.map(\.id) == [retained.id])
        let markers = try await RecordingDeletionJournal(root: journalRoot).entries()
        precondition(markers.map(\.recordingID) == [deleted.id])
        await deleteTransport.setDeletedIDs([])
        await deleteModel.refresh()
        precondition(deleteModel.recordings.map(\.id) == [retained.id]) // snapshot antigo não ressuscita
        await deleteTransport.setOnline(false)
        let offlineDeletedModel = CloudLibraryViewModel(importer: deleteTransport,
            cache: MacLibraryCache(root: deletionRoot.appendingPathComponent("Library")),
            transcriptionDelivery: MacTranscriptionDelivery(root: root.appendingPathComponent("delete-empty-delivery")),
            deletionJournal: RecordingDeletionJournal(root: journalRoot),
            deletionPurger: MacRecordingDeletionPurger(root: deletionRoot))
        await offlineDeletedModel.refresh()
        precondition(offlineDeletedModel.recordings.map(\.id) == [retained.id])

        // Exclusão INICIADA no Mac: intenção offline sobrevive à reabertura e
        // só o UUID confirmado é enviado quando a conexão retorna.
        let macConfirmed = fixture()
        let macSpared = fixture()
        let queueRoot = root.appendingPathComponent("mac-deletion-queue", isDirectory: true)
        let queueJournal = queueRoot.appendingPathComponent("Deletions", isDirectory: true)
        let queueCache = queueRoot.appendingPathComponent("Library", isDirectory: true)
        let queueTransport = OfflineTransport(envelopes: [macConfirmed, macSpared])
        await queueTransport.setOnline(true)
        let queueModel = CloudLibraryViewModel(importer: queueTransport, cache: MacLibraryCache(root: queueCache),
            transcriptionDelivery: MacTranscriptionDelivery(root: queueRoot.appendingPathComponent("TranscriptionDelivery")),
            deletionJournal: RecordingDeletionJournal(root: queueJournal), deletionPurger: MacRecordingDeletionPurger(root: queueRoot))
        await queueModel.refresh()
        precondition(queueModel.recordings.count == 2)
        await queueTransport.setOnline(false)
        await queueModel.deleteRecording(id: macConfirmed.id)
        precondition(queueModel.recordings.map(\.id) == [macSpared.id])
        precondition(queueModel.pendingDeletionCount == 1)
        let notYetSent = await queueTransport.requestedDeletions()
        precondition(notYetSent.isEmpty)
        let reopenedQueue = CloudLibraryViewModel(importer: queueTransport, cache: MacLibraryCache(root: queueCache),
            transcriptionDelivery: MacTranscriptionDelivery(root: queueRoot.appendingPathComponent("TranscriptionDelivery")),
            deletionJournal: RecordingDeletionJournal(root: queueJournal), deletionPurger: MacRecordingDeletionPurger(root: queueRoot))
        await reopenedQueue.refresh()
        precondition(reopenedQueue.recordings.map(\.id) == [macSpared.id])
        precondition(reopenedQueue.pendingDeletionCount == 1)
        await queueTransport.setOnline(true)
        await reopenedQueue.refresh()
        precondition(reopenedQueue.pendingDeletionCount == 0)
        precondition(reopenedQueue.recordings.map(\.id) == [macSpared.id])
        let sentDeletions = await queueTransport.requestedDeletions()
        precondition(sentDeletions == [macConfirmed.id])
        let sentJournal = try await RecordingDeletionJournal(root: queueJournal).entries()
        precondition(sentJournal.count == 1 && sentJournal[0].cloudAcknowledged)

        // O tombstone foi confirmado, mas um escritor ficou offline entre o
        // upload de um derivado e sua verificação posterior de exclusão.
        await queueTransport.addLateArtifact(macConfirmed.id)
        await reopenedQueue.refresh()
        let repeatedDeleteCount = await queueTransport.deletionCount(macConfirmed.id)
        precondition(repeatedDeleteCount == 1, "Polling não deve reenviar exclusões a cada refresh")
        var sweepDate = Date(timeIntervalSince1970: 10_000)
        let sweepOnRestart = CloudLibraryViewModel(importer: queueTransport,
            cache: MacLibraryCache(root: queueCache),
            transcriptionDelivery: MacTranscriptionDelivery(root: queueRoot.appendingPathComponent("TranscriptionDelivery")),
            deletionJournal: RecordingDeletionJournal(root: queueJournal), deletionPurger: MacRecordingDeletionPurger(root: queueRoot),
            deletionSweepDate: { sweepDate })
        await sweepOnRestart.refresh()
        let orphanSurvived = await queueTransport.hasLateArtifact(macConfirmed.id)
        precondition(!orphanSurvived, "Reabertura deve recolher upload tardio de reunião já excluída")
        precondition(sweepOnRestart.recordings.map(\.id) == [macSpared.id])
        await queueTransport.addLateArtifact(macConfirmed.id)
        sweepDate.addTimeInterval(299)
        await sweepOnRestart.refresh()
        let throttledCount = await queueTransport.deletionCount(macConfirmed.id)
        precondition(throttledCount == 2)
        sweepDate.addTimeInterval(1)
        await queueTransport.setOnline(false)
        await sweepOnRestart.refresh()
        precondition(sweepOnRestart.syncWarning != nil)
        await queueTransport.setOnline(true)
        await sweepOnRestart.refresh()
        let retriedCount = await queueTransport.deletionCount(macConfirmed.id)
        let orphanAfterRetry = await queueTransport.hasLateArtifact(macConfirmed.id)
        precondition(retriedCount == 3 && !orphanAfterRetry, "Falha não pode adiar o retry por cinco minutos")
        await queueTransport.addLateArtifact(macConfirmed.id)
        sweepDate.addTimeInterval(-600)
        await sweepOnRestart.refresh()
        let countAfterClockChange = await queueTransport.deletionCount(macConfirmed.id)
        precondition(countAfterClockChange == 4, "Relógio regressivo não bloqueia a limpeza")
        sweepOnRestart.setSyncEnabled(false, persist: false)
        sweepDate.addTimeInterval(300)
        await sweepOnRestart.refresh()
        let countWhilePaused = await queueTransport.deletionCount(macConfirmed.id)
        precondition(countWhilePaused == 4, "Sincronização desativada não envia exclusões")

        // Se a intenção não pode ser persistida, nem o cache nem a nuvem são
        // alterados. Não existe ocultação otimista que finja sucesso.
        let badJournal = root.appendingPathComponent("unwritable-journal")
        let badTransport = OfflineTransport(envelopes: [macConfirmed, macSpared])
        await badTransport.setOnline(true)
        let safeModel = CloudLibraryViewModel(importer: badTransport,
            cache: MacLibraryCache(root: root.appendingPathComponent("safe-library")),
            transcriptionDelivery: MacTranscriptionDelivery(root: root.appendingPathComponent("safe-delivery")),
            deletionJournal: RecordingDeletionJournal(root: badJournal), deletionPurger: MacRecordingDeletionPurger(root: queueRoot))
        await safeModel.refresh()
        try Data([1]).write(to: badJournal) // um arquivo ocupa o lugar do diretório
        await safeModel.deleteRecording(id: macConfirmed.id)
        precondition(safeModel.recordings.count == 2)
        precondition(safeModel.errorMessage != nil)
        let rejectedRequests = await badTransport.requestedDeletions()
        precondition(rejectedRequests.isEmpty)

        print("PASS: exclusão no Mac, fila offline/reabertura, limpeza de uploads tardios, limite de cinco minutos, retry após falha, relógio regressivo, sync pausado, cache/áudio e ausência de ressurreição; demais gravações preservadas.")
    }

    static func fixture(recordingID: UUID = UUID(), audio: CloudAudioDescriptor? = nil) -> CloudRecordingEnvelope {
        CloudRecordingEnvelope(schemaVersion: 2, recordingID: recordingID, title: "Reunião sintética",
            createdAt: Date(timeIntervalSince1970: 100), startedAt: nil, endedAt: nil, duration: 10,
            state: "saved", notes: "", languageIdentifier: "pt-BR", captureSessionID: nil,
            audio: audio ?? CloudAudioDescriptor(format: "m4a", totalBytes: 0, duration: 10, checksum: nil, artifacts: []),
            transcript: CloudTranscript(id: UUID(), languageIdentifier: "pt-BR", engine: "fixture", engineVersion: "1",
                text: "Transcrição sintética", segments: []), speakers: [], analysis: nil)
    }

    static func refinement(for envelope: CloudRecordingEnvelope) -> CloudMacRefinement {
        CloudMacRefinement(schemaVersion: 1, id: UUID(), recordingID: envelope.recordingID,
            sourceTranscriptID: envelope.transcript!.id, createdAt: Date(timeIntervalSince1970: 200),
            profileRaw: "balanced", analysis: CloudMeetingAnalysis(id: UUID(), summary: "Resumo sintético", items: []),
            engineVersion: "fixture")
    }
}
