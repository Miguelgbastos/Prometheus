import AVFoundation
import CloudKit
import CryptoKit
import Foundation

actor AutomaticQueueEnricher: MacAutomaticEnriching {
    private var count = 0
    let hold: Bool
    let failOnce: Bool
    let invalidOnce: Bool
    init(hold: Bool = false, failOnce: Bool = false, invalidOnce: Bool = false) { self.hold = hold; self.failOnce = failOnce; self.invalidOnce = invalidOnce }
    func calls() -> Int { count }
    func enrich(envelope: CloudRecordingEnvelope, url: URL, store: MacTranscriptionStore,
                profile: MacRefinementProfile) async throws -> CloudMacTranscription {
        count += 1
        if invalidOnce && count == 1 { throw MacRefinementError.invalidOutput }
        if failOnce && count == 1 { throw URLError(.cannotConnectToHost) }
        if hold { while true { try await Task.sleep(for: .milliseconds(20)) } }
        guard let checkpoint = try await store.load(for: envelope) else { throw MacTranscriptionError.invalidCheckpoint }
        let analysis = CloudMeetingAnalysis(id: UUID(), summary: "Resumo simulado", items: [])
        _ = try await store.update(for: envelope, transcriptID: checkpoint.transcriptID) { $0.analysis = analysis }
        return .init(schemaVersion: 3, recordingID: envelope.id, sourceTranscriptID: envelope.transcript?.id,
            sourceAudio: envelope.audio, createdAt: .now, transcript: checkpoint.transcript, analysis: analysis, speakers: [])
    }
}

actor AutomaticQueueDatabase: RecordingDeletionDatabase {
    let root: URL
    private var records: [CKRecord.ID: CKRecord] = [:]
    private var readCount = 0
    func reads() -> Int { readCount }
    init(root: URL) { self.root = root }
    func install(_ record: CKRecord) { records[record.recordID] = record.copy() as? CKRecord }
    func record(_ id: CKRecord.ID) throws -> CKRecord {
        readCount += 1
        guard let record = records[id] else { throw CKError(.unknownItem) }; return record.copy() as! CKRecord
    }
    func saveUnchanged(_ record: CKRecord) throws {
        if let current = records[record.recordID], current["revision"] as? Int != record["revision"] as? Int { throw CKError(.serverRecordChanged) }
        let copy = record.copy() as! CKRecord
        copy["revision"] = (((copy["revision"] as? Int) ?? 0) + 1) as NSNumber
        if let url = (copy["transcription"] as? CKAsset)?.fileURL {
            let stored = root.appendingPathComponent("result-\(UUID()).json")
            try FileManager.default.copyItem(at: url, to: stored); copy["transcription"] = CKAsset(fileURL: stored)
        }
        records[record.recordID] = copy
    }
    func remove(_ id: CKRecord.ID) { records.removeValue(forKey: id) }
}
actor AutomaticQueueTransport: MacCloudTransport {
    let envelope: CloudRecordingEnvelope
    let directory: URL
    let downloaded: Bool
    let additionalEnvelopes: [CloudRecordingEnvelope]
    let onImport: @MainActor @Sendable () -> Void
    private var deliveredVersions = 0
    private var uploadDatabase: AutomaticQueueDatabase?
    private var uploadEnabled = false
    func configureUpload(_ database: AutomaticQueueDatabase, enabled: Bool) { uploadDatabase = database; uploadEnabled = enabled }
    func publicationScope() async -> MacCloudPublicationScope {
        .init(container: "fixture", environment: "Production", accountHash: "test")
    }
    func isCapturePublished(_ value: CloudRecordingEnvelope) async throws -> Bool {
        guard let uploadDatabase else { return false }
        return try await CloudRecordingPublicationVerifier(store: uploadDatabase).isPublished(value)
    }
    func uploadCapture(_ envelope: CloudRecordingEnvelope, directory: URL) async throws {
        guard uploadEnabled, let uploadDatabase else { throw URLError(.notConnectedToInternet) }
        let parent = CKRecord(recordType: "PrometheusRecording", recordID: CloudRecordingDeletionTransport.parentID(envelope.id))
        parent["envelope"] = try JSONEncoder.prometheusCloudEncoder.encode(envelope) as NSData
        await uploadDatabase.install(parent)
        for item in envelope.audio.artifacts {
            let artifact = CKRecord(recordType: "PrometheusAudioArtifact", recordID: CloudRecordingDeletionTransport.artifactID(envelope.id, name: item.remoteName))
            artifact["recording"] = CKRecord.Reference(recordID: parent.recordID, action: .none)
            artifact["remoteName"] = item.remoteName as NSString
            artifact["checksum"] = item.checksum as NSString?
            artifact["byteCount"] = item.byteCount as NSNumber
            await uploadDatabase.install(artifact)
        }
        let catalog = CKRecord(recordType: "PrometheusLibrary", recordID: .init(recordName: "prometheus-library-v1"))
        catalog["recordingIDs"] = [parent.recordID.recordName] as NSArray
        await uploadDatabase.install(catalog)
    }
    func deliveryCount() -> Int { deliveredVersions }
    init(envelope: CloudRecordingEnvelope, directory: URL, downloaded: Bool = true,
         additionalEnvelopes: [CloudRecordingEnvelope] = [],
         onImport: @escaping @MainActor @Sendable () -> Void = {}) {
        self.envelope = envelope; self.directory = directory; self.downloaded = downloaded; self.onImport = onImport
        self.additionalEnvelopes = additionalEnvelopes
    }
    func delete(_ entry: RecordingDeletionEntry) {}
    func list() -> [CloudRecordingEnvelope] { [envelope] + additionalEnvelopes }
    func importOriginalAudio(for envelope: CloudRecordingEnvelope) async -> URL { await onImport(); return directory }
    func existingAudioDirectory(for envelope: CloudRecordingEnvelope) -> URL? { downloaded ? directory : nil }
    func save(refinement: CloudMacRefinement) {}
    func refinement(for recordingID: UUID) -> CloudMacRefinement? { nil }
    func save(speakerEdits: CloudMacSpeakerEdits) {}
    func save(transcription: CloudMacTranscription) { deliveredVersions += 1 }
}
actor AutomaticQueueSpeech: MacSpeechRecognizing {
    var calls = 0
    private let hold: Bool
    init(hold: Bool = false) { self.hold = hold }
    func count() -> Int { calls }
    func prepare(locale: String) throws { guard locale == "pt-BR" else { throw MacTranscriptionError.languageUnsupported } }
    func recognize(url: URL, locale: String) async throws -> [CloudTranscriptSegment] {
        calls += 1
        if hold { while true { try await Task.sleep(for: .milliseconds(20)) } }
        let audio = try AVAudioFile(forReading: url)
        let duration = Double(audio.length) / audio.processingFormat.sampleRate
        return [.init(id: UUID(), startTime: 0, endTime: duration, text: "Fala sintética para validar a fila automática.", speakerID: nil, confidence: 1)]
    }
}

@MainActor private final class AutomaticResourceFixture {
    var powered = false
    var wifi = false
}

@main struct MacAutomaticWorkChecks {
    @MainActor static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("automatic-queue-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("audio.m4a")
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 22_050)!
        buffer.frameLength = 22_050
        for index in 0..<22_050 { buffer.floatChannelData![0][index] = Float(sin(Double(index) / 15) * 0.1) }
        do {
            let file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 96_000])
            try file.write(from: buffer)
        }
        let bytes = try Data(contentsOf: url)
        let checksum = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let source = try AVAudioFile(forReading: url)
        let duration = Double(source.length) / source.processingFormat.sampleRate
        let descriptor = CloudAudioDescriptor(format: "m4a", totalBytes: Int64(bytes.count), duration: duration,
            checksum: checksum, artifacts: [.init(remoteName: "audio.m4a", checksum: checksum, byteCount: Int64(bytes.count))])
        // Reproduz a corrida real: captura pronta, publicação ainda pendente.
        // Nem uma tentativa de envio malsucedida pode iniciar claims/STT.
        let publicationRoot = root.appendingPathComponent("publication")
        let captureStore = MacLocalRecordingStore(root: publicationRoot.appendingPathComponent("captures"))
        let draft = MacCaptureDraft(id: UUID(), createdAt: .now, title: "Publicação pendente")
        let captureURL = try await captureStore.begin(draft)
        try FileManager.default.copyItem(at: url, to: captureURL)
        let capture = try await captureStore.finish(draft)
        let publicationDB = AutomaticQueueDatabase(root: publicationRoot)
        let publicationService = CloudAutomaticProcessingStore(store: publicationDB)
        let publicationEnrichment = CloudAutomaticProcessingStore(store: publicationDB, enrichment: true)
        let publicationTransport = AutomaticQueueTransport(envelope: capture.envelope, directory: capture.directory)
        await publicationTransport.configureUpload(publicationDB, enabled: false)
        let publicationLibrary = CloudLibraryViewModel(importer: publicationTransport,
            cache: MacLibraryCache(root: publicationRoot.appendingPathComponent("library")),
            transcriptionDelivery: MacTranscriptionDelivery(root: publicationRoot.appendingPathComponent("delivery")),
            deletionJournal: RecordingDeletionJournal(root: publicationRoot.appendingPathComponent("deletions")),
            localRecordingStore: captureStore)
        await publicationLibrary.enableLocalRecordings()
        let publicationSpeech = AutomaticQueueSpeech()
        let publicationSTT = MacTranscriptionCoordinator(store: MacTranscriptionStore(root: publicationRoot.appendingPathComponent("stt")), recognizer: publicationSpeech)
        let publicationWorker = MacAutomaticProcessingCoordinator(store: publicationService, owner: UUID(),
            enrichmentStore: publicationEnrichment, enricher: AutomaticQueueEnricher(), acceptsWork: { true }, resourcesAllowWork: { true })
        precondition(publicationLibrary.pendingCaptureIDs.contains(capture.envelope.id))
        publicationWorker.tick(library: publicationLibrary, transcription: publicationSTT)
        precondition(publicationWorker.activeRecordingID == nil)
        precondition(publicationWorker.status(for: capture.envelope, library: publicationLibrary)?.detail.contains("envio desta reunião") == true)
        await publicationLibrary.publishLocalRecordings() // Falha simulada; continua aguardando envio.
        let publicationReads = await publicationDB.reads() // Confirmação do envio pode consultar o pai.
        publicationWorker.tick(library: publicationLibrary, transcription: publicationSTT)
        let pendingReads = await publicationDB.reads(), pendingSpeech = await publicationSpeech.count()
        precondition(pendingReads == publicationReads && pendingSpeech == 0 && publicationWorker.activeRecordingID == nil)
        await publicationTransport.configureUpload(publicationDB, enabled: true)
        await publicationLibrary.publishLocalRecordings()
        precondition(!publicationLibrary.pendingCaptureIDs.contains(capture.envelope.id))
        for _ in 0..<3 {
            publicationWorker.tick(library: publicationLibrary, transcription: publicationSTT)
            for _ in 0..<500 where publicationWorker.activeRecordingID != nil { try await Task.sleep(for: .milliseconds(20)) }
        }
        let publishedResult = try await publicationEnrichment.completedResult(for: capture.envelope)
        let publishedSpeech = await publicationSpeech.count()
        precondition(publishedResult?.analysis != nil && publishedSpeech == 1)

        var envelope = CloudRecordingEnvelope(schemaVersion: 3, recordingID: UUID(), title: "Sintética", createdAt: .now,
            startedAt: .now, endedAt: .now, duration: duration, state: "completed", notes: "", languageIdentifier: "pt-BR",
            captureSessionID: UUID(), audio: descriptor, transcript: nil, speakers: nil, analysis: nil)
        envelope.macWorkRequest = .init(id: UUID(), requestedAt: .now, fallbackAt: .now.addingTimeInterval(1_800), profile: "efficient", schedule: "automatic")
        // Mesmo após confirmação local, a leitura pode ainda não encontrar o pai.
        // Isso é espera de publicação, não erro de conexão nem autorização para criar claim.
        let invisibleDB = AutomaticQueueDatabase(root: root)
        let invisibleStore = CloudAutomaticProcessingStore(store: invisibleDB)
        do {
            _ = try await invisibleStore.acquire(envelope, owner: UUID())
            preconditionFailure("Processou reunião ainda indisponível")
        } catch let error as CloudMacWorkError { precondition(error == .sourceNotPublished) }
        let invisibleLibrary = CloudLibraryViewModel(importer: AutomaticQueueTransport(envelope: envelope, directory: root),
            cache: MacLibraryCache(root: root.appendingPathComponent("invisible-library")),
            transcriptionDelivery: MacTranscriptionDelivery(root: root.appendingPathComponent("invisible-delivery")),
            deletionJournal: RecordingDeletionJournal(root: root.appendingPathComponent("invisible-deletions")))
        await invisibleLibrary.refresh()
        let invisibleSpeech = AutomaticQueueSpeech()
        let invisibleSTT = MacTranscriptionCoordinator(store: MacTranscriptionStore(root: root.appendingPathComponent("invisible-stt")), recognizer: invisibleSpeech)
        let invisibleWorker = MacAutomaticProcessingCoordinator(store: invisibleStore, owner: UUID(), acceptsWork: { true }, resourcesAllowWork: { true })
        invisibleWorker.tick(library: invisibleLibrary, transcription: invisibleSTT)
        for _ in 0..<500 where invisibleWorker.activeRecordingID != nil { try await Task.sleep(for: .milliseconds(20)) }
        let unavailable = invisibleWorker.status(for: envelope, library: invisibleLibrary)
        precondition(unavailable?.detail.contains("ficar disponível no iCloud") == true)
        precondition((unavailable?.retryAt?.timeIntervalSinceNow ?? 100) <= 15)
        let invisibleCalls = await invisibleSpeech.count()
        precondition(invisibleCalls == 0)
        let visibleParent = CKRecord(recordType: "PrometheusRecording", recordID: CloudRecordingDeletionTransport.parentID(envelope.id))
        visibleParent["envelope"] = try JSONEncoder.prometheusCloudEncoder.encode(envelope) as NSData
        await invisibleDB.install(visibleParent)
        // Retoma pelo tick periódico, sem clicar em Tentar novamente.
        try await Task.sleep(for: .seconds(16))
        invisibleWorker.tick(library: invisibleLibrary, transcription: invisibleSTT)
        for _ in 0..<500 where invisibleWorker.activeRecordingID != nil { try await Task.sleep(for: .milliseconds(20)) }
        let resumedResult = try await invisibleStore.completedResult(for: envelope)
        let resumedCalls = await invisibleSpeech.count()
        precondition(resumedResult != nil && resumedCalls == 1)
        let db = AutomaticQueueDatabase(root: root)
        let parent = CKRecord(recordType: "PrometheusRecording", recordID: CloudRecordingDeletionTransport.parentID(envelope.id))
        parent["envelope"] = try JSONEncoder.prometheusCloudEncoder.encode(envelope) as NSData
        await db.install(parent)
        let service = CloudAutomaticProcessingStore(store: db)
        let library = CloudLibraryViewModel(importer: AutomaticQueueTransport(envelope: envelope, directory: root),
            cache: MacLibraryCache(root: root.appendingPathComponent("library")),
            transcriptionDelivery: MacTranscriptionDelivery(root: root.appendingPathComponent("delivery")),
            deletionJournal: RecordingDeletionJournal(root: root.appendingPathComponent("deletions")))
        await library.refresh()
        let speech = AutomaticQueueSpeech()
        let transcription = MacTranscriptionCoordinator(store: MacTranscriptionStore(root: root.appendingPathComponent("checkpoints")), recognizer: speech)
        let disabled = MacAutomaticProcessingCoordinator(store: service, owner: UUID(), acceptsWork: { false }, resourcesAllowWork: { true })
        disabled.tick(library: library, transcription: transcription)
        precondition(disabled.activeRecordingID == nil)
        precondition(disabled.status(for: envelope, library: library)?.detail.contains("Automação desativada") == true)
        let worker = MacAutomaticProcessingCoordinator(store: service, owner: UUID(), acceptsWork: { true }, resourcesAllowWork: { true })
        library.setSyncEnabled(false, persist: false)
        worker.tick(library: library, transcription: transcription)
        precondition(worker.activeRecordingID == nil)
        precondition(worker.status(for: envelope, library: library)?.detail.contains("Sincronização pausada") == true)
        library.setSyncEnabled(true, persist: false)
        library.captureIsActive = { true }
        worker.tick(library: library, transcription: transcription)
        precondition(worker.activeRecordingID == nil)
        precondition(worker.status(for: envelope, library: library)?.detail.contains("gravação tem prioridade") == true)
        library.captureIsActive = { false }
        worker.tick(library: library, transcription: transcription)
        for _ in 0..<500 where worker.activeRecordingID != nil { try await Task.sleep(for: .milliseconds(20)) }
        precondition(worker.activeRecordingID == nil)
        let result = try await service.completedResult(for: envelope)
        precondition(result?.recordingID == envelope.id && result?.sourceAudio == descriptor)
        precondition(transcription.checkpoints[envelope.id]?.isComplete == true)
        let count = await speech.count()
        precondition(count == 1)
        let second = MacAutomaticProcessingCoordinator(store: service, owner: UUID(), acceptsWork: { true }, resourcesAllowWork: { true })
        second.tick(library: library, transcription: transcription)
        for _ in 0..<500 where second.activeRecordingID != nil { try await Task.sleep(for: .milliseconds(20)) }
        precondition(second.activeRecordingID == nil)
        let after = await speech.count()
        precondition(after == 1)
        let enrichment = CloudAutomaticProcessingStore(store: db, enrichment: true)
        let enricher = AutomaticQueueEnricher()
        let automatic = MacAutomaticProcessingCoordinator(store: service, owner: UUID(),
            enrichmentStore: enrichment, enricher: enricher, acceptsWork: { true }, resourcesAllowWork: { true })
        for _ in 0..<3 {
            automatic.tick(library: library, transcription: transcription)
            for _ in 0..<500 where automatic.activeRecordingID != nil { try await Task.sleep(for: .milliseconds(20)) }
        }
        let refined = try await enrichment.completedResult(for: envelope)
        precondition(refined?.analysis != nil && refined?.speakers != nil)
        precondition(automatic.status(for: envelope, library: library)?.step == .completed)
        precondition(automatic.status(for: envelope, library: library)?.running == false)
        var changedRequest = envelope
        let request = envelope.macWorkRequest!
        changedRequest.macWorkRequest = .init(id: request.id, requestedAt: request.requestedAt,
            fallbackAt: request.fallbackAt, profile: "quality", schedule: request.schedule)
        precondition(automatic.status(for: changedRequest, library: library)?.step != .completed)
        var editedMetadata = envelope
        editedMetadata.title = "Título editado"; editedMetadata.notes = "Notas editadas"
        precondition(automatic.status(for: editedMetadata, library: library)?.step == .completed)
        let enrichedCalls = await enricher.calls()
        precondition(enrichedCalls == 1)
        let reopenedAutomatic = MacAutomaticProcessingCoordinator(store: service, owner: UUID(),
            enrichmentStore: enrichment, enricher: enricher, acceptsWork: { true }, resourcesAllowWork: { true })
        for _ in 0..<3 {
            reopenedAutomatic.tick(library: library, transcription: transcription)
            for _ in 0..<500 where reopenedAutomatic.activeRecordingID != nil { try await Task.sleep(for: .milliseconds(20)) }
        }
        let reopenedCalls = await enricher.calls()
        let reusedSpeechCalls = await speech.count()
        precondition(reopenedCalls == 1 && reusedSpeechCalls == 1)

        // Relançamento sem abrir a reunião: o checkpoint existe só no disco.
        // Ausente/parcial não autoriza novo STT; completo retoma enriquecimento.
        for savedState in ["absent", "partial", "complete", "retry", "invalid", "deliveryFailure"] {
            let savedEnvelope = CloudRecordingEnvelope(schemaVersion: 3, recordingID: UUID(), title: "Retomada sintética",
                createdAt: .now, startedAt: nil, endedAt: nil, duration: duration, state: "completed", notes: "",
                languageIdentifier: "pt-BR", captureSessionID: nil, audio: descriptor, transcript: nil, speakers: nil, analysis: nil)
            let folder = root.appendingPathComponent("reopen-\(savedState)")
            let progress = MacTranscriptionStore(root: folder.appendingPathComponent("progress"))
            let completed = ["complete", "retry", "invalid", "deliveryFailure"].contains(savedState)
            if savedState != "absent" {
                try await progress.save(.init(schemaVersion: 1, recordingID: savedEnvelope.id, transcriptID: UUID(),
                    sourceAudio: descriptor, sourceTranscriptID: nil, localeIdentifier: "pt-BR", engineVersion: "fixture",
                    duration: duration, chunks: completed ? [[.init(id: UUID(), startTime: 0, endTime: duration,
                        text: "Conteúdo já transcrito e salvo.", speakerID: nil, confidence: 1)]] : [], isComplete: completed))
            }
            let withoutProgress = CloudRecordingEnvelope(schemaVersion: 3, recordingID: UUID(), title: "Sem checkpoint",
                createdAt: .now.addingTimeInterval(1), startedAt: nil, endedAt: nil, duration: duration, state: "completed",
                notes: "", languageIdentifier: "pt-BR", captureSessionID: nil, audio: descriptor,
                transcript: nil, speakers: nil, analysis: nil)
            let transport = AutomaticQueueTransport(envelope: withoutProgress, directory: root,
                additionalEnvelopes: [savedEnvelope])
            if savedState == "deliveryFailure" {
                // Arquivo no lugar da pasta: simula falha ao persistir a fila.
                try Data("fixture".utf8).write(to: folder.appendingPathComponent("delivery"))
            }
            let savedLibrary = CloudLibraryViewModel(importer: transport,
                cache: MacLibraryCache(root: folder.appendingPathComponent("library")),
                transcriptionDelivery: MacTranscriptionDelivery(root: folder.appendingPathComponent("delivery")),
                deletionJournal: RecordingDeletionJournal(root: folder.appendingPathComponent("deletions")))
            await savedLibrary.refresh()
            precondition(savedLibrary.recordings.first?.id == withoutProgress.id)
            let savedSpeech = AutomaticQueueSpeech()
            let savedSTT = MacTranscriptionCoordinator(store: progress, recognizer: savedSpeech)
            let savedEnricher = AutomaticQueueEnricher(failOnce: savedState == "retry", invalidOnce: savedState == "invalid")
            let savedWorker = MacAutomaticProcessingCoordinator(store: service, owner: UUID(), enrichmentStore: enrichment,
                enricher: savedEnricher, acceptsWork: { true }, resourcesAllowWork: { true })
            precondition(savedSTT.checkpoints.isEmpty)
            for attempt in 0..<3 {
                savedWorker.tick(library: savedLibrary, transcription: savedSTT)
                for _ in 0..<500 where savedWorker.activeRecordingID != nil { try await Task.sleep(for: .milliseconds(20)) }
                if ["retry", "invalid"].contains(savedState), attempt == 0 {
                    precondition(savedWorker.status(for: savedEnvelope, library: savedLibrary)?.step == .retry)
                    precondition((savedWorker.status(for: savedEnvelope, library: savedLibrary)?.retryAt != nil) == (savedState == "retry"))
                    if savedState == "invalid" {
                        for _ in 0..<3 { savedWorker.tick(library: savedLibrary, transcription: savedSTT) }
                        let attempts = await savedEnricher.calls()
                        precondition(attempts == 1 && savedWorker.activeRecordingID == nil)
                        precondition(savedWorker.status(for: savedEnvelope, library: savedLibrary)?.detail.contains("validação") == true)
                    }
                    savedWorker.retry(savedEnvelope, library: savedLibrary, transcription: savedSTT)
                    savedWorker.retry(savedEnvelope, library: savedLibrary, transcription: savedSTT) // duplo clique
                }
            }
            let generationCount = await savedEnricher.calls()
            let speechCount = await savedSpeech.count()
            let delivered = await transport.deliveryCount()
            precondition(generationCount == (["retry", "invalid"].contains(savedState) ? 2 : completed ? 1 : 0) && speechCount == 0)
            precondition(delivered == (completed && savedState != "deliveryFailure" ? 1 : 0))
            precondition((savedSTT.checkpoints[savedEnvelope.id]?.analysis != nil) == completed)
            precondition(savedSTT.checkpoints[withoutProgress.id] == nil)
            precondition(savedWorker.status(for: withoutProgress, library: savedLibrary) == nil)
            precondition(savedWorker.status(for: savedEnvelope, library: savedLibrary)?.step ==
                (savedState == "deliveryFailure" ? .retry : completed ? .completed : nil))
            if savedState == "deliveryFailure" {
                precondition(savedWorker.status(for: savedEnvelope, library: savedLibrary)?.detail.contains("fila de envio") == true)
            }
        }

        for interrupt in [false, true] {
            let sourceID = UUID()
            let phoneText = CloudTranscript(id: sourceID, languageIdentifier: "pt-BR", engine: "iPhone", engineVersion: "fixture",
                text: "Texto inicial preservado", segments: [.init(id: UUID(), startTime: 0, endTime: duration,
                    text: "Texto inicial preservado", speakerID: nil, confidence: 1)])
            var fallback = CloudRecordingEnvelope(schemaVersion: 3, recordingID: UUID(), title: "Fallback sintético", createdAt: .now,
                startedAt: nil, endedAt: nil, duration: duration, state: "completed", notes: "", languageIdentifier: "pt-BR",
                captureSessionID: nil, audio: descriptor, transcript: phoneText, speakers: [], analysis: nil)
            let requested = Date().addingTimeInterval(-3_600)
            fallback.macWorkRequest = .init(id: UUID(), requestedAt: requested, fallbackAt: requested.addingTimeInterval(1_800),
                profile: "quality", schedule: "whenCharging")
            let fallbackParent = CKRecord(recordType: "PrometheusRecording", recordID: CloudRecordingDeletionTransport.parentID(fallback.id))
            fallbackParent["envelope"] = try JSONEncoder.prometheusCloudEncoder.encode(fallback) as NSData
            await db.install(fallbackParent)
            let folder = root.appendingPathComponent("fallback-\(interrupt)")
            let fallbackLibrary = CloudLibraryViewModel(importer: AutomaticQueueTransport(envelope: fallback, directory: root),
                cache: MacLibraryCache(root: folder.appendingPathComponent("library")),
                transcriptionDelivery: MacTranscriptionDelivery(root: folder.appendingPathComponent("delivery")),
                deletionJournal: RecordingDeletionJournal(root: folder.appendingPathComponent("deletions")))
            await fallbackLibrary.refresh()
            let resources = AutomaticResourceFixture(); resources.powered = true
            let fallbackSpeech = AutomaticQueueSpeech()
            let progress = MacTranscriptionStore(root: folder.appendingPathComponent("progress"))
            // Simula um trecho iniciado antes do fallback, com a origem anterior.
            try await progress.save(.init(schemaVersion: 1, recordingID: fallback.id, transcriptID: UUID(), sourceAudio: descriptor,
                sourceTranscriptID: nil, localeIdentifier: "pt-BR", engineVersion: "fixture", duration: duration, chunks: [], isComplete: false))
            let fallbackSTT = MacTranscriptionCoordinator(store: progress, recognizer: fallbackSpeech)
            let fallbackEnricher = AutomaticQueueEnricher(hold: interrupt)
            let fallbackWorker = MacAutomaticProcessingCoordinator(store: service, owner: UUID(),
                enrichmentStore: enrichment, enricher: fallbackEnricher, acceptsWork: { true },
                scheduleResources: { .init(externalPower: resources.powered, wifi: true) }, resourcesAllowWork: { true })
            fallbackWorker.tick(library: fallbackLibrary, transcription: fallbackSTT)
            if interrupt {
                for _ in 0..<500 {
                    if await fallbackEnricher.calls() == 1 { break }
                    try await Task.sleep(for: .milliseconds(20))
                }
                resources.powered = false
            }
            for _ in 0..<500 where fallbackWorker.activeRecordingID != nil { try await Task.sleep(for: .milliseconds(20)) }
            let received = try await enrichment.completedResult(for: fallback)
            if interrupt {
                precondition(received == nil)
                precondition(fallbackWorker.status(for: fallback, library: fallbackLibrary)?.step == .waiting)
                let callsBeforeUnsafeRetry = await fallbackEnricher.calls()
                fallbackWorker.retry(fallback, library: fallbackLibrary, transcription: fallbackSTT)
                precondition(fallbackWorker.activeRecordingID == nil)
                let callsAfterUnsafeRetry = await fallbackEnricher.calls()
                precondition(callsAfterUnsafeRetry == callsBeforeUnsafeRetry)
                precondition(fallbackSTT.checkpoints[fallback.id]?.isComplete == true)
                resources.powered = true
                let resumed = MacAutomaticProcessingCoordinator(store: service, owner: UUID(), enrichmentStore: enrichment,
                    enricher: AutomaticQueueEnricher(), acceptsWork: { true },
                    scheduleResources: { .init(externalPower: resources.powered, wifi: true) }, resourcesAllowWork: { true })
                resumed.tick(library: fallbackLibrary, transcription: fallbackSTT)
                for _ in 0..<500 where resumed.activeRecordingID != nil { try await Task.sleep(for: .milliseconds(20)) }
                let delivered = try await enrichment.completedResult(for: fallback)
                precondition(delivered?.sourceTranscriptID == sourceID && delivered?.analysis != nil)
            } else { precondition(received?.sourceTranscriptID == sourceID && received?.analysis != nil) }
            let fallbackSpeechCalls = await fallbackSpeech.count()
            precondition(fallbackSpeechCalls == 1)
            let parentAfter = try await db.record(fallbackParent.recordID)
            precondition(parentAfter["envelope"] as? Data == fallbackParent["envelope"] as? Data)
        }
        // Condições simuladas, nunca muda Wi-Fi ou energia do Mac da pessoa.
        for scenario in ["whenCharging", "wifiAndCharging", "powerLostDuringImport", "powerLostDuringSpeech"] {
            let folder = root.appendingPathComponent(scenario)
            var scheduled = CloudRecordingEnvelope(schemaVersion: 3, recordingID: UUID(), title: "Agenda sintética", createdAt: .now,
                startedAt: .now, endedAt: .now, duration: duration, state: "completed", notes: "", languageIdentifier: "pt-BR",
                captureSessionID: UUID(), audio: descriptor, transcript: nil, speakers: nil, analysis: nil)
            let schedule = scenario == "wifiAndCharging" ? "wifiAndCharging" : "whenCharging"
            scheduled.macWorkRequest = .init(id: UUID(), requestedAt: .now, fallbackAt: .now.addingTimeInterval(1_800), profile: "balanced", schedule: schedule)
            let scheduledParent = CKRecord(recordType: "PrometheusRecording", recordID: CloudRecordingDeletionTransport.parentID(scheduled.id))
            scheduledParent["envelope"] = try JSONEncoder.prometheusCloudEncoder.encode(scheduled) as NSData
            await db.install(scheduledParent)
            let resources = AutomaticResourceFixture()
            let scheduledTransport = AutomaticQueueTransport(envelope: scheduled, directory: root,
                downloaded: scenario != "powerLostDuringImport", onImport: { resources.powered = false })
            let scheduledLibrary = CloudLibraryViewModel(importer: scheduledTransport,
                cache: MacLibraryCache(root: folder.appendingPathComponent("library")),
                transcriptionDelivery: MacTranscriptionDelivery(root: folder.appendingPathComponent("delivery")),
                deletionJournal: RecordingDeletionJournal(root: folder.appendingPathComponent("deletions")))
            await scheduledLibrary.refresh()
            let recognizer = AutomaticQueueSpeech(hold: scenario == "powerLostDuringSpeech")
            let progressStore = MacTranscriptionStore(root: folder.appendingPathComponent("checkpoints"))
            let savedTranscriptID = UUID()
            if scenario == "powerLostDuringSpeech" {
                try await progressStore.save(.init(schemaVersion: 1, recordingID: scheduled.id, transcriptID: savedTranscriptID,
                    sourceAudio: descriptor, sourceTranscriptID: nil, localeIdentifier: "pt-BR", engineVersion: "Fixture",
                    duration: duration, chunks: [], isComplete: false))
            }
            let stt = MacTranscriptionCoordinator(store: progressStore, recognizer: recognizer)
            let scheduledWorker = MacAutomaticProcessingCoordinator(store: service, owner: UUID(), acceptsWork: { true },
                scheduleResources: { .init(externalPower: resources.powered, wifi: resources.wifi) }, resourcesAllowWork: { true })
            scheduledWorker.tick(library: scheduledLibrary, transcription: stt)
            precondition(scheduledWorker.activeRecordingID == nil)
            let initialStatus = try await service.status(for: scheduled)
            precondition(initialStatus == nil) // nem assume a lease
            resources.powered = true
            if schedule == "wifiAndCharging" {
                scheduledWorker.tick(library: scheduledLibrary, transcription: stt)
                precondition(scheduledWorker.activeRecordingID == nil)
                resources.wifi = true
            }
            scheduledWorker.tick(library: scheduledLibrary, transcription: stt)
            if scenario == "powerLostDuringSpeech" {
                for _ in 0..<300 {
                    if await recognizer.count() > 0 { break }
                    try await Task.sleep(for: .milliseconds(20))
                }
                let startedCount = await recognizer.count()
                precondition(startedCount == 1)
                resources.powered = false
            }
            for _ in 0..<500 where scheduledWorker.activeRecordingID != nil || stt.isBusy { try await Task.sleep(for: .milliseconds(20)) }
            precondition(scheduledWorker.activeRecordingID == nil && !stt.isBusy)
            let completed = try await service.completedResult(for: scheduled)
            if scenario.hasPrefix("powerLost") {
                precondition(completed == nil)
                let status = try await service.status(for: scheduled)
                precondition(status?.completedResult == nil && status!.expiresAt < Date())
                if scenario == "powerLostDuringImport" {
                    let calls = await recognizer.count()
                    precondition(calls == 0)
                }
                else {
                    precondition(stt.checkpoints[scheduled.id]?.transcriptID == savedTranscriptID && stt.checkpoints[scheduled.id]?.isComplete == false)
                    resources.powered = true
                    let resumedSTT = MacTranscriptionCoordinator(store: progressStore, recognizer: AutomaticQueueSpeech())
                    let resumed = MacAutomaticProcessingCoordinator(store: service, owner: UUID(), acceptsWork: { true },
                        scheduleResources: { .init(externalPower: resources.powered, wifi: resources.wifi) }, resourcesAllowWork: { true })
                    resumed.tick(library: scheduledLibrary, transcription: resumedSTT)
                    for _ in 0..<500 where resumed.activeRecordingID != nil { try await Task.sleep(for: .milliseconds(20)) }
                    let resumedResult = try await service.completedResult(for: scheduled)
                    precondition(resumedResult?.transcript.id == savedTranscriptID)
                }
                precondition(scheduledWorker.message.contains("Progresso preservado"))
            } else {
                precondition(completed?.recordingID == scheduled.id)
                precondition(stt.checkpoints[scheduled.id]?.isComplete == true)
                let calls = await recognizer.count()
                precondition(calls == 1)
            }
            let parentAfter = try await db.record(scheduledParent.recordID)
            precondition(parentAfter["envelope"] as? Data == scheduledParent["envelope"] as? Data)
        }
        // Recuperar um backup é ação de biblioteca, não consentimento para IA.
        let restoredEnvelope = CloudRecordingEnvelope(schemaVersion: 3, recordingID: UUID(), title: "Restaurada sintética", createdAt: .now,
            startedAt: nil, endedAt: nil, duration: duration, state: "restored", notes: "", languageIdentifier: "pt-BR",
            captureSessionID: UUID(), audio: descriptor, transcript: nil, speakers: nil, analysis: nil)
        let restoredLibrary = CloudLibraryViewModel(importer: AutomaticQueueTransport(envelope: restoredEnvelope, directory: root),
            cache: MacLibraryCache(root: root.appendingPathComponent("restored-library")),
            deletionJournal: RecordingDeletionJournal(root: root.appendingPathComponent("restored-deletions")))
        await restoredLibrary.refresh()
        let restoredSpeech = AutomaticQueueSpeech(), restoredEnricher = AutomaticQueueEnricher()
        let restoredTranscription = MacTranscriptionCoordinator(store: MacTranscriptionStore(root: root.appendingPathComponent("restored-checkpoints")), recognizer: restoredSpeech)
        precondition(restoredLibrary.recordings.contains { $0.id == restoredEnvelope.id })
        let restoredWorker = MacAutomaticProcessingCoordinator(store: service, owner: UUID(), enrichmentStore: enrichment,
            enricher: restoredEnricher, acceptsWork: { true }, resourcesAllowWork: { true })
        restoredWorker.tick(library: restoredLibrary, transcription: restoredTranscription)
        precondition(restoredWorker.activeRecordingID == nil)
        let restoredSpeechCalls = await restoredSpeech.count(), restoredEnrichmentCalls = await restoredEnricher.calls()
        precondition(restoredSpeechCalls == 0 && restoredEnrichmentCalls == 0)
        let preserved = try Data(contentsOf: url)
        precondition(SHA256.hash(data: preserved) == SHA256.hash(data: bytes))
        try MacAutomaticStatusLayoutChecks.run()
        print("PASS: STT → enriquecimento; reabertura sem repetir IA; checkpoint frio sem abrir a reunião; ausência/parcial não inicia STT nem bloqueia a seguinte; refinamento após fallback com texto inicial preservado; perda de energia durante download/STT/enriquecimento; leases exclusivos; original preservado. Sem microfone, IA ou iCloud reais.")
    }
}
