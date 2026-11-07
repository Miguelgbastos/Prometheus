import CloudKit
import Foundation
import Observation
import SwiftData

/// Estados apresentados pela biblioteca local. Eles descrevem a última
/// tentativa de espelhamento; nunca mudam a validade do áudio local.
nonisolated enum CloudRecordingSyncState: String, Sendable {
    case localOnly
    case uploading
    case synced
    case needsAttention

    var userMessage: String {
        switch self {
        case .localOnly: "Aguardando sincronização"
        case .uploading: "Sincronizando com o iCloud"
        case .synced: "Sincronizado com o iCloud"
        case .needsAttention: "Sincronização precisa de atenção"
        }
    }
}

/// Transporte CloudKit para o banco privado da pessoa. O índice SwiftData
/// continua local: esta camada carrega um envelope independente de paths de
/// sandbox e os artefatos originais sem reencodar nem substituir arquivos.
nonisolated protocol PhoneCloudRecordingTransport: Sendable {
    func exchangeMeetingMetadata(_ id: UUID, local: MeetingMetadataValues, state: MeetingMetadataState?) async throws -> MeetingMetadataExchange?
    func upload(_ plan: CloudRecordingTransferPlan) async throws
    func uploadMetadata(_ envelope: CloudRecordingEnvelope) async throws
    func isAudioPublished(_ envelope: CloudRecordingEnvelope) async throws -> Bool
    func macRefinement(for id: UUID) async throws -> CloudMacRefinement?
    func macSpeakerEdits(for id: UUID) async throws -> CloudMacSpeakerEdits?
    func macTranscription(for id: UUID) async throws -> CloudMacTranscription?
    func isDeleted(_ id: UUID) async throws -> Bool
    func delete(_ entry: RecordingDeletionEntry) async throws
    func incomingMacRecordings() async throws -> [CloudRecordingEnvelope]
    func downloadMacAudio(_ envelope: CloudRecordingEnvelope, to destination: URL) async throws
    func downloadRestoredArtifact(_ artifact: CloudAudioArtifact, envelope: CloudRecordingEnvelope, to destination: URL) async throws
    func automaticMacResult(for envelope: CloudRecordingEnvelope) async throws -> CloudMacTranscription?
    func automaticMacEnrichment(for envelope: CloudRecordingEnvelope) async throws -> CloudMacTranscription?
    func automaticMacStatus(for envelope: CloudRecordingEnvelope) async throws -> CloudMacWorkLease?
}

extension PhoneCloudRecordingTransport {
    func isAudioPublished(_ envelope: CloudRecordingEnvelope) async throws -> Bool { false }
    func downloadRestoredArtifact(_ artifact: CloudAudioArtifact, envelope: CloudRecordingEnvelope, to destination: URL) async throws { throw URLError(.notConnectedToInternet) }
    func exchangeMeetingMetadata(_ id: UUID, local: MeetingMetadataValues, state: MeetingMetadataState?) async throws -> MeetingMetadataExchange? { nil }
    func automaticMacStatus(for envelope: CloudRecordingEnvelope) async throws -> CloudMacWorkLease? { nil }
    func automaticMacResult(for envelope: CloudRecordingEnvelope) async throws -> CloudMacTranscription? { nil }
    func automaticMacEnrichment(for envelope: CloudRecordingEnvelope) async throws -> CloudMacTranscription? { nil }
    func incomingMacRecordings() async throws -> [CloudRecordingEnvelope] { [] }
    func downloadMacAudio(_ envelope: CloudRecordingEnvelope, to destination: URL) async throws {
        throw URLError(.notConnectedToInternet)
    }
}

actor CloudRecordingTransport: PhoneCloudRecordingTransport {
    private let meetingMetadata: CloudMeetingMetadataStore
    private let automaticWork: CloudAutomaticProcessingStore
    static let containerIdentifier = "iCloud.com.miguelbastos.prometheus.sync"
    private static let libraryRecordID = CKRecord.ID(recordName: "prometheus-library-v1")

    private let database: CKDatabase
    private let deletion: CloudRecordingDeletionTransport

    init() {
        database = CKContainer(identifier: Self.containerIdentifier).privateCloudDatabase
        deletion = CloudRecordingDeletionTransport(database: database)
        automaticWork = CloudAutomaticProcessingStore(database: database)
        meetingMetadata = CloudMeetingMetadataStore(database: database)
    }

    init(container: CKContainer) {
        database = container.privateCloudDatabase
        deletion = CloudRecordingDeletionTransport(database: database)
        automaticWork = CloudAutomaticProcessingStore(database: database)
        meetingMetadata = CloudMeetingMetadataStore(database: database)
    }

    func isAudioPublished(_ envelope: CloudRecordingEnvelope) async throws -> Bool {
        try await CloudRecordingPublicationVerifier(database: database).isPublished(envelope)
    }

    func exchangeMeetingMetadata(_ id: UUID, local: MeetingMetadataValues, state: MeetingMetadataState?) async throws -> MeetingMetadataExchange? {
        try await meetingMetadata.exchange(recordingID: id, local: local, state: state)
    }

    func automaticMacResult(for envelope: CloudRecordingEnvelope) async throws -> CloudMacTranscription? {
        try await automaticWork.completedResult(for: envelope)
    }
    func automaticMacEnrichment(for envelope: CloudRecordingEnvelope) async throws -> CloudMacTranscription? {
        try await CloudAutomaticProcessingStore(database: database, enrichment: true).completedResult(for: envelope)
    }
    func automaticMacStatus(for envelope: CloudRecordingEnvelope) async throws -> CloudMacWorkLease? {
        try await automaticWork.status(for: envelope)
    }

    func isDeleted(_ id: UUID) async throws -> Bool { try await deletion.isDeleted(id) }
    func delete(_ entry: RecordingDeletionEntry) async throws { try await deletion.delete(entry) }

    func incomingMacRecordings() async throws -> [CloudRecordingEnvelope] {
        let catalog: CKRecord
        do { catalog = try await database.record(for: Self.libraryRecordID) }
        catch let error as CKError where error.code == .unknownItem { return [] }
        var incoming: [CloudRecordingEnvelope] = []
        for name in (catalog["recordingIDs"] as? [String]) ?? [] {
            guard name.hasPrefix("recording-"), let id = UUID(uuidString: String(name.dropFirst(10))) else { continue }
            let record: CKRecord
            do { record = try await database.record(for: CKRecord.ID(recordName: name)) }
            catch let error as CKError where error.code == .unknownItem { continue }
            guard record["deletedAt"] == nil, let data = record["envelope"] as? Data, data.count <= 1_048_576 else { continue }
            guard let envelope = try? JSONDecoder.prometheusCloudDecoder.decode(CloudRecordingEnvelope.self, from: data) else { continue }
            guard envelope.originDevice == "mac" else { continue }
            // Um registro legado/futuro/inválido não bloqueia os demais.
            guard envelope.recordingID == id, envelope.isValidMacCapture || envelope.restoredTransferManifest != nil else { continue }
            incoming.append(envelope)
        }
        return incoming
    }

    func downloadMacAudio(_ envelope: CloudRecordingEnvelope, to destination: URL) async throws {
        guard envelope.isValidMacCapture else { throw PhoneMacRecordingImportError.invalidEnvelope }
        try await deletion.requireLive(envelope.recordingID)
        let record = try await database.record(for: CloudRecordingDeletionTransport.artifactID(envelope.recordingID, name: "audio.m4a"))
        guard record["remoteName"] as? String == "audio.m4a",
              record["checksum"] as? String == envelope.audio.checksum,
              (record["byteCount"] as? NSNumber)?.int64Value == envelope.audio.totalBytes,
              let source = (record["audio"] as? CKAsset)?.fileURL else { throw PhoneMacRecordingImportError.invalidAudio }
        try FileManager.default.copyItem(at: source, to: destination)
        try await deletion.requireLive(envelope.recordingID)
    }
    func downloadRestoredArtifact(_ artifact: CloudAudioArtifact, envelope: CloudRecordingEnvelope, to destination: URL) async throws {
        guard let manifest = envelope.restoredTransferManifest, manifest.artifacts.contains(artifact) else { throw LibraryRestoreTransferError.unsupported }
        try await deletion.requireLive(envelope.recordingID)
        let record = try await database.record(for: CloudRecordingDeletionTransport.artifactID(envelope.recordingID, name: artifact.remoteName))
        guard record["remoteName"] as? String == artifact.remoteName,
              record["checksum"] as? String == artifact.checksum,
              (record["byteCount"] as? NSNumber)?.int64Value == artifact.byteCount,
              let source = (record["audio"] as? CKAsset)?.fileURL,
              (try source.resourceValues(forKeys: [.fileSizeKey]).fileSize) == Int(artifact.byteCount) else { throw LibraryRestoreTransferError.integrity }
        try FileManager.default.copyItem(at: source, to: destination)
        try await deletion.requireLive(envelope.recordingID)
    }

    func upload(_ plan: CloudRecordingTransferPlan) async throws {
        try await deletion.requireLive(plan.envelope.recordingID, allowMissing: true)
        let parentID = CKRecord.ID(recordName: "recording-\(plan.envelope.recordingID.uuidString.lowercased())")

        for item in plan.uploads {
            let artifactID = CKRecord.ID(
                recordName: "artifact-\(plan.envelope.recordingID.uuidString.lowercased())-\(stableIdentifier(for: item.artifact.remoteName))"
            )
            let record = try await existingOrNewRecord(
                type: "PrometheusAudioArtifact",
                id: artifactID
            )
            record["recording"] = CKRecord.Reference(recordID: parentID, action: .none)
            record["remoteName"] = item.artifact.remoteName as NSString
            record["checksum"] = item.artifact.checksum as NSString?
            record["byteCount"] = item.artifact.byteCount as NSNumber
            record["audio"] = CKAsset(fileURL: item.localURL)
            try await deletion.saveChild(record, recordingID: plan.envelope.recordingID, allowMissingParent: true)
        }

        try await uploadMetadata(plan.envelope, parentID: parentID)
    }

    /// Atualiza somente o envelope da reunião. A transcrição, os falantes e a
    /// análise podem ser concluídos depois do áudio; este caminho não recria,
    /// move ou reenvia os assets originais.
    func uploadMetadata(_ envelope: CloudRecordingEnvelope) async throws {
        let parentID = CKRecord.ID(recordName: "recording-\(envelope.recordingID.uuidString.lowercased())")
        try await uploadMetadata(envelope, parentID: parentID)
    }

    private func uploadMetadata(_ envelope: CloudRecordingEnvelope, parentID: CKRecord.ID) async throws {
        let record = try await existingOrNewRecord(type: "PrometheusRecording", id: parentID)
        guard record["deletedAt"] == nil else { throw RecordingDeletionError.deleted }
        record["schemaVersion"] = envelope.schemaVersion as NSNumber
        record["updatedAt"] = Date() as NSDate
        record["envelope"] = try JSONEncoder.prometheusCloudEncoder.encode(envelope) as NSData
        try await deletion.saveUnchanged(record)
        try await ensureCatalogContains(recordingID: envelope.recordingID)
    }

    /// O catálogo tem um ID fixo e elimina a necessidade de uma query indexada
    /// no banco privado recém-criado. Ele só contém IDs, nunca áudio ou texto.
    func ensureCatalogContains(recordingID: UUID) async throws {
        let catalog = try await existingOrNewRecord(
            type: "PrometheusLibrary",
            id: Self.libraryRecordID
        )
        let currentIDs = (catalog["recordingIDs"] as? [String])
            ?? (catalog["recordingIDs"] as? [NSString])?.map(String.init)
            ?? []
        let recordName = "recording-\(recordingID.uuidString.lowercased())"
        guard !currentIDs.contains(recordName) else { return }

        catalog["recordingIDs"] = (currentIDs + [recordName]).map { $0 as NSString }
        catalog["updatedAt"] = Date() as NSDate
        try await deletion.saveUnchanged(catalog)
    }

    /// Lê o único refinamento publicado pelo companion Mac para esta reunião.
    /// A validação de versão da transcrição acontece no coordenador, no ator
    /// principal, onde os modelos SwiftData estão disponíveis.
    func macRefinement(for recordingID: UUID) async throws -> CloudMacRefinement? {
        let recordID = CKRecord.ID(recordName: "refinement-\(recordingID.uuidString.lowercased())")
        do {
            let record = try await database.record(for: recordID)
            guard let data = record["payload"] as? Data else { return nil }
            let refinement = try JSONDecoder.prometheusCloudDecoder.decode(CloudMacRefinement.self, from: data)
            guard refinement.schemaVersion <= CloudMacRefinement.currentSchemaVersion else { return nil }
            return refinement
        } catch let error as CKError where error.code == .unknownItem {
            return nil
        }
    }

    /// Lê a alteração de nomes publicada pelo companion Mac. O iPhone valida
    /// a transcrição e os IDs de falantes antes de aplicar qualquer campo.
    func macSpeakerEdits(for recordingID: UUID) async throws -> CloudMacSpeakerEdits? {
        let recordID = CKRecord.ID(recordName: "speaker-edits-\(recordingID.uuidString.lowercased())")
        do {
            let record = try await database.record(for: recordID)
            guard let data = record["payload"] as? Data else { return nil }
            let edits = try JSONDecoder.prometheusCloudDecoder.decode(CloudMacSpeakerEdits.self, from: data)
            guard edits.schemaVersion <= CloudMacSpeakerEdits.currentSchemaVersion else { return nil }
            return edits
        } catch let error as CKError where error.code == .unknownItem {
            return nil
        }
    }

    private func existingOrNewRecord(type: CKRecord.RecordType, id: CKRecord.ID) async throws -> CKRecord {
        do {
            return try await database.record(for: id)
        } catch let error as CKError where error.code == .unknownItem {
            return CKRecord(recordType: type, recordID: id)
        }
    }

    func macTranscription(for recordingID: UUID) async throws -> CloudMacTranscription? {
        let recordID = CKRecord.ID(recordName: "mac-transcription-\(recordingID.uuidString.lowercased())")
        do {
            let record = try await database.record(for: recordID)
            guard let url = (record["transcription"] as? CKAsset)?.fileURL else { return nil }
            let bytes = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max
            guard bytes <= CloudMacTranscription.maximumPayloadBytes else { return nil }
            let data = try Data(contentsOf: url)
            guard data.count <= CloudMacTranscription.maximumPayloadBytes else { return nil }
            return try JSONDecoder.prometheusCloudDecoder.decode(CloudMacTranscription.self, from: data)
        } catch let error as CKError where error.code == .unknownItem { return nil }
    }

    private func stableIdentifier(for remoteName: String) -> String {
        let hex = remoteName.utf8.map { String(format: "%02x", $0) }.joined()
        return hex.isEmpty ? "audio" : hex
    }
}

extension JSONEncoder {
    nonisolated static let prometheusCloudEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()
}

extension JSONDecoder {
    nonisolated static let prometheusCloudDecoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}

/// Ponte entre os modelos locais (MainActor/SwiftData) e o transporte actor.
/// Falhas de rede/iCloud são registradas como pendentes para uma nova tentativa
/// e não bloqueiam captura, reprodução ou processamento local.
@MainActor
@Observable
final class CloudRecordingSyncCoordinator {
    private let inbox: PhoneMacAudioInbox
    private let restoredSupport: URL?
    private var isReceivingMacRecordings = false
    private var incomingErrorMessage: String?
    private let transport: any PhoneCloudRecordingTransport
    private let deletionJournal: RecordingDeletionJournal
    private let isProcessing: (UUID) -> Bool
    private var isFlushingDeletions = false
    private var lastDeletionSweep = [UUID: Date]()
    private(set) var deletedRecordingIDs = Set<UUID>()
    private var inFlightRecordingIDs = Set<UUID>()

    private(set) var latestStatusMessage: String?
    private(set) var latestErrorMessage: String?

    init(transport: any PhoneCloudRecordingTransport = CloudRecordingTransport(),
         deletionJournal: RecordingDeletionJournal = RecordingDeletionJournal(),
         isProcessing: @escaping (UUID) -> Bool = { _ in false },
         inbox: PhoneMacAudioInbox = PhoneMacAudioInbox(), restoredSupport: URL? = nil) {
        self.transport = transport
        self.deletionJournal = deletionJournal
        self.isProcessing = isProcessing
        self.inbox = inbox
        self.restoredSupport = restoredSupport
    }

    /// A intenção precisa estar em disco ANTES do áudio/SwiftData desaparecer.
    func deleteRecording(id: UUID, in context: ModelContext, enabled: Bool) async throws {
        let descriptor = FetchDescriptor<Recording>(predicate: #Predicate { $0.id == id })
        guard let recording = try context.fetch(descriptor).first else { return }
        try await deleteRecording(recording, in: context, enabled: enabled)
    }

    func deleteRecording(_ recording: Recording, in context: ModelContext, enabled: Bool) async throws {
        guard !isProcessing(recording.id), recording.state == .completed || recording.state == .failed else {
            throw RecordingDeletionError.busy
        }
        let names = (try? CloudRecordingTransferPlanner.plan(for: recording))?.envelope.audio.artifacts.map(\.remoteName) ?? []
        try await deletionJournal.record(RecordingDeletionEntry(recordingID: recording.id, deletedAt: .now,
            artifactNames: names, localAudioPath: RecordingFileManager.persistentPath(for: recording.originalAudioURL)))
        deletedRecordingIDs.insert(recording.id)
        latestStatusMessage = "Exclusão registrada. Sincronizando com os outros aparelhos."
        await flushDeletions(in: context, enabled: enabled)
    }

    func applyPendingLocalDeletions(in context: ModelContext) async throws {
        let entries = try await deletionJournal.entries()
        deletedRecordingIDs.formUnion(entries.map(\.recordingID))
        for entry in entries {
            guard !inFlightRecordingIDs.contains(entry.recordingID), !isProcessing(entry.recordingID) else { continue }
            let id = entry.recordingID
            let matches = try context.fetch(FetchDescriptor<Recording>(predicate: #Predicate { $0.id == id }))
            // A exclusão explícita também remove nomes/atribuições guardados
            // antes de reidentificar; tombstone já está persistido neste ponto.
            try DiarizationReviewHistory.remove(recordingID: id)
            if let path = entry.localAudioPath {
                let url = RecordingFileManager.resolvedURL(for: path)
                let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                    appropriateFor: nil, create: false)
                let allowed = ["OriginalAudio", "CapturedSessions", "ImportedAudio"].map { support.appendingPathComponent($0) }
                guard let root = allowed.first(where: { url.standardizedFileURL.path.hasPrefix($0.path + "/") }) else {
                    throw RecordingDeletionError.unsafePath
                }
                if root.lastPathComponent == "OriginalAudio", url.pathExtension == "m4a" {
                    try RecordingDeletionFiles.remove(url.appendingPathExtension("parts"), beneath: root)
                    try RecordingDeletionFiles.remove(url.appendingPathExtension("originals"), beneath: root)
                }
                if root.lastPathComponent == "ImportedAudio" {
                    let directory = url.deletingLastPathComponent()
                    guard url.lastPathComponent == "audio.m4a", UUID(uuidString: directory.lastPathComponent) != nil,
                          directory.deletingLastPathComponent().standardizedFileURL == root.standardizedFileURL else {
                        throw RecordingDeletionError.unsafePath
                    }
                    try RecordingDeletionFiles.remove(directory, beneath: root)
                } else { try RecordingDeletionFiles.remove(url, beneath: root) }
            }
            for recording in matches { context.delete(recording) }
            if !matches.isEmpty { try context.save() }
        }
    }

    func flushDeletions(in context: ModelContext, enabled: Bool) async {
        guard !isFlushingDeletions else { return }
        isFlushingDeletions = true
        defer { isFlushingDeletions = false }
        do {
            try await applyPendingLocalDeletions(in: context)
            let entries = try await deletionJournal.entries()
            guard !entries.isEmpty else { return }
            guard enabled else {
                latestStatusMessage = "Exclusão salva. Será sincronizada quando o iCloud for ativado."
                return
            }
            for entry in entries {
                guard !inFlightRecordingIDs.contains(entry.recordingID) else { continue }
                // Varredura limitada para remover um resultado tardio cujo
                // escritor perdeu a conexão antes da verificação pós-envio.
                if entry.cloudAcknowledged, let last = lastDeletionSweep[entry.recordingID],
                   Date().timeIntervalSince(last) < 300 { continue }
                try await transport.delete(entry)
                try await deletionJournal.acknowledge(entry.recordingID)
                lastDeletionSweep[entry.recordingID] = .now
            }
            latestStatusMessage = "Exclusões sincronizadas com o iCloud."
            latestErrorMessage = nil
        } catch {
            latestErrorMessage = "Exclusão pendente de sincronização. \(error.localizedDescription)"
        }
    }

    func syncIfNeeded(recording: Recording, in modelContext: ModelContext, enabled: Bool) async {
        guard enabled, recording.modelContext != nil, !deletedRecordingIDs.contains(recording.id),
              !inFlightRecordingIDs.contains(recording.id) else { return }
        guard recording.state == .completed, recording.hasOriginalAudio else { return }

        inFlightRecordingIDs.insert(recording.id)
        defer {
            inFlightRecordingIDs.remove(recording.id)
            if deletedRecordingIDs.contains(recording.id) {
                Task { await self.flushDeletions(in: modelContext, enabled: enabled) }
            }
        }

        var audioConfirmed = false
        do {
            guard try await !deletionJournal.contains(recording.id) else { return }
            if try await transport.isDeleted(recording.id) {
                try await deletionJournal.record(RecordingDeletionEntry(recordingID: recording.id, deletedAt: .now,
                    artifactNames: [], localAudioPath: RecordingFileManager.persistentPath(for: recording.originalAudioURL)))
                deletedRecordingIDs.insert(recording.id)
                return
            }
            guard !deletedRecordingIDs.contains(recording.id) else { return }
            // Lê/mescla ANTES de republicar o envelope legado. Dessa forma,
            // o primeiro upgrade não transforma uma edição local em baseline
            // confirmada nem sobrescreve uma edição já recebida do Mac.
            let exchangedMetadata = try await syncMeetingMetadata(recording, in: modelContext)
            let plan: CloudRecordingTransferPlan
            if let origin = recording.macOriginEnvelope {
                // Este arquivo já foi validado integralmente na recepção.
                // Não calcula SHA de horas de áudio no MainActor a cada poll.
                plan = .init(envelope: origin, uploads: [])
            } else {
                guard recording.cloudSourceEnvelopeData == nil else { throw PhoneMacRecordingImportError.conflict }
                plan = try CloudRecordingTransferPlanner.plan(for: recording)
            }
            // Depois que o áudio foi enviado, os dados derivados podem evoluir:
            // transcrição, falantes e análise são republicados sem reenviar os
            // arquivos imutáveis de áudio.
            if recording.cloudSourceEnvelopeData != nil {
                // O Mac continua dono do envelope de captura. Não reenvia
                // áudio nem substitui seus metadados por uma versão do iPhone.
                guard recording.macOriginEnvelope?.audio == plan.envelope.audio else { throw PhoneMacRecordingImportError.conflict }
                audioConfirmed = true
            } else if try await transport.isAudioPublished(plan.envelope) {
                audioConfirmed = true
                recording.audioAsset?.cloudStatusRaw = CloudRecordingSyncState.synced.rawValue
                try modelContext.save()
                try await transport.uploadMetadata(plan.envelope)
            } else {
                recording.audioAsset?.cloudStatusRaw = CloudRecordingSyncState.uploading.rawValue
                try? modelContext.save()
                try await transport.upload(plan)
                guard !deletedRecordingIDs.contains(recording.id) else { return }
                audioConfirmed = true
                recording.audioAsset?.cloudStatusRaw = CloudRecordingSyncState.synced.rawValue
                try? modelContext.save()
                latestStatusMessage = "Biblioteca sincronizada com o iCloud."
            }

            if !exchangedMetadata { _ = try await syncMeetingMetadata(recording, in: modelContext) }

            var shouldPublishUpdatedEnvelope = false
            guard !deletedRecordingIDs.contains(recording.id) else { return }
            if let refinement = try await transport.macRefinement(for: recording.id) {
                shouldPublishUpdatedEnvelope = try acceptMacRefinement(
                    refinement,
                    recording: recording,
                    in: modelContext
                ) || shouldPublishUpdatedEnvelope
            }
            if let speakerEdits = try await transport.macSpeakerEdits(for: recording.id) {
                shouldPublishUpdatedEnvelope = apply(
                    speakerEdits: speakerEdits,
                    to: recording,
                    in: modelContext
                ) || shouldPublishUpdatedEnvelope
            }
            if shouldPublishUpdatedEnvelope && recording.cloudSourceEnvelopeData == nil {
                // Publica novamente para que o Mac passe a mostrar os dados
                // oficiais da reunião, sem reenviar o áudio.
                let updatedPlan = try CloudRecordingTransferPlanner.plan(for: recording)
                try await transport.uploadMetadata(updatedPlan.envelope)
                latestStatusMessage = "Alterações do Mac sincronizadas."
            }
            if let request = plan.envelope.macWorkRequest,
               let status = try await transport.automaticMacStatus(for: plan.envelope),
               let job = recording.processingJobs.first(where: { $0.id == request.id }),
               job.claimedByDeviceID != status.owner || job.claimExpiresAt != status.expiresAt {
                job.claimedByDeviceID = status.owner; job.claimExpiresAt = status.expiresAt
                try modelContext.save()
            }
            if !isProcessing(recording.id), let request = plan.envelope.macWorkRequest,
               let automatic = try await transport.automaticMacResult(for: plan.envelope),
               automatic.sourceTranscriptID == nil, !isProcessing(recording.id),
               recording.modelContext === modelContext, !deletedRecordingIDs.contains(recording.id),
               recording.processingJobs.contains(where: { $0.id == request.id && $0.state == .waitingForMac }) {
                _ = try acceptMacTranscription(automatic, recording: recording, audio: plan.envelope.audio, in: modelContext,
                    profile: ProcessingProfile(rawValue: request.profile) ?? .balanced)
                if recording.preferredTranscriptChoiceData == nil, recording.transcripts.isEmpty,
                   let target = MeetingVersionSelection.target(resultID: automatic.id, in: recording) {
                    try MeetingVersionSelection.choose(target, recording: recording, in: modelContext)
                }
                guard MeetingVersionSelection.resolve(recording).macVersion?.id == automatic.id else { return }
                if let job = recording.processingJobs.first(where: { $0.id == request.id && $0.state == .waitingForMac }) {
                    job.stateRaw = JobState.completed.rawValue; job.completedAt = .now
                    try modelContext.save()
                }
                latestStatusMessage = "Transcrição concluída automaticamente no Mac."
            }
            if !isProcessing(recording.id), let enriched = try await transport.automaticMacEnrichment(for: plan.envelope),
               !isProcessing(recording.id), !deletedRecordingIDs.contains(recording.id) {
                if try acceptMacTranscription(enriched, recording: recording, audio: plan.envelope.audio, in: modelContext) {
                    latestStatusMessage = "Resumo e falantes do Mac recebidos como versão refinada."
                }
            }
            if let version = try await transport.macTranscription(for: recording.id) {
                let hadMacVersion = recording.processingJobs.flatMap(\.results).contains { $0.macTranscriptionData != nil }
                // Não republica o envelope: o iPhone mantém a transcrição
                // oficial e a versão recebida é um resultado independente.
                #if DEBUG
                let originalTranscriptIDs = recording.transcripts.map(\.id)
                let originalActiveResult = recording.activeResultID
                let originalSpeakers = recording.speakers.map { "\($0.id)|\($0.displayName)|\($0.localLabel)" }.sorted()
                #endif
                if try acceptMacTranscription(version, recording: recording, audio: plan.envelope.audio, in: modelContext) {
                    latestStatusMessage = "Transcrição do Mac recebida como versão separada."
                    if recording.macOriginEnvelope != nil, !hadMacVersion, recording.transcripts.isEmpty,
                       recording.preferredTranscriptChoiceData == nil,
                       let target = MeetingVersionSelection.target(resultID: version.id, in: recording) {
                        try MeetingVersionSelection.choose(target, recording: recording, in: modelContext)
                    }
                }
                #if DEBUG
                if recording.processingJobs.flatMap(\.results).contains(where: {
                    $0.id == version.id && $0.macTranscription?.revisionID == version.revisionID
                }) {
                    writeReturnDiagnostic(hasAnalysis: version.analysis != nil, hasSpeakers: version.speakers != nil,
                        originalsPreserved: originalTranscriptIDs == recording.transcripts.map(\.id)
                            && originalActiveResult == recording.activeResultID
                            && originalSpeakers == recording.speakers.map { "\($0.id)|\($0.displayName)|\($0.localLabel)" }.sorted())
                }
                #endif
            }
            latestErrorMessage = nil
        } catch {
            // O próximo launch, retorno ao primeiro plano ou salvamento de
            // reunião tenta novamente. Nenhum dado local é apagado aqui.
            // Uma falha ao buscar um resultado derivado não torna pendente
            // um áudio já enviado e não deve provocar novo upload do original.
            if !audioConfirmed {
                recording.audioAsset?.cloudStatusRaw = CloudRecordingSyncState.needsAttention.rawValue
            }
            try? modelContext.save()
            latestErrorMessage = error.localizedDescription
        }
    }

    @discardableResult
    func syncMeetingMetadata(_ recording: Recording, in context: ModelContext) async throws -> Bool {
        guard recording.modelContext === context, !deletedRecordingIDs.contains(recording.id) else { return false }
        let previousState = recording.cloudMetadataStateData
        let state = try previousState.map { try JSONDecoder().decode(MeetingMetadataState.self, from: $0) }
        let sent = MeetingMetadataValues(title: recording.title, notes: recording.notes)
        guard let exchange = try await transport.exchangeMeetingMetadata(recording.id, local: sent, state: state) else { return false }
        let deleted = try await deletionJournal.contains(recording.id)
        guard !deleted, recording.modelContext === context, !deletedRecordingIDs.contains(recording.id),
              recording.cloudMetadataStateData == previousState else { return true }
        let beforeApply = MeetingMetadataValues(title: recording.title, notes: recording.notes)
        // Digitação enquanto a rede aguardava tem prioridade local. O novo
        // baseline permite publicar ou sinalizar conflito na próxima rodada.
        if recording.title == sent.title { recording.title = exchange.local.title }
        if recording.notes == sent.notes { recording.notes = exchange.local.notes }
        recording.cloudMetadataStateData = try JSONEncoder().encode(exchange.state)
        do { try context.save() }
        catch {
            recording.title = beforeApply.title; recording.notes = beforeApply.notes
            recording.cloudMetadataStateData = previousState
            throw error
        }
        return true
    }

    func resolveMeetingMetadata(_ field: MeetingMetadataField, keepLocal: Bool, expectedRemoteVersion: UUID,
                                recording: Recording, in context: ModelContext) throws {
        guard recording.modelContext === context, !deletedRecordingIDs.contains(recording.id),
              try !RecordingDeletionJournal.markerExists(recording.id),
              let data = recording.cloudMetadataStateData else { throw MeetingMetadataError.invalid }
        var state = try JSONDecoder().decode(MeetingMetadataState.self, from: data)
        guard state.isValid else { throw MeetingMetadataError.invalid }
        guard state.conflicts[field.rawValue]?.remoteVersion == expectedRemoteVersion else { throw MeetingMetadataError.conflict }
        let previous = MeetingMetadataValues(title: recording.title, notes: recording.notes)
        var local = previous
        state.resolve(field, keepLocal: keepLocal, local: &local)
        recording.title = local.title; recording.notes = local.notes
        recording.cloudMetadataStateData = try JSONEncoder().encode(state)
        do { try context.save() }
        catch { recording.title = previous.title; recording.notes = previous.notes; recording.cloudMetadataStateData = data; throw error }
    }

    #if DEBUG
    /// Evidência técnica mínima, sem UUID, título, transcrição, nome, áudio,
    /// path de gravação ou erro bruto. Não consulta nem exporta o banco.
    private func writeReturnDiagnostic(hasAnalysis: Bool, hasSpeakers: Bool, originalsPreserved: Bool) {
        let report: [String: Any] = ["schemaVersion": 2, "status": "received",
            "hasAnalysis": hasAnalysis, "hasSpeakers": hasSpeakers, "originalsPreserved": originalsPreserved,
            "checkedAt": ISO8601DateFormatter().string(from: .now)]
        do {
            let root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                appropriateFor: nil, create: true).appendingPathComponent("CloudSyncDiagnostics", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys])
                .write(to: root.appendingPathComponent("mac-return.json"), options: .atomic)
        } catch { /* Diagnóstico nunca altera o estado de sincronização. */ }
    }
    #endif

    /// Aplica somente um refinamento correspondente à transcrição atual. Um
    /// resultado com origem diferente fica no iCloud para auditoria, mas nunca
    /// substitui a reunião depois que ela foi reprocessada no iPhone.
    func acceptMacRefinement(
        _ refinement: CloudMacRefinement,
        recording: Recording,
        in modelContext: ModelContext
    ) throws -> Bool {
        guard let transcript = recording.transcripts.max(by: { $0.createdAt < $1.createdAt }),
              recording.state == .completed, recording.modelContext === modelContext,
              !deletedRecordingIDs.contains(recording.id),
              try !RecordingDeletionJournal.markerExists(recording.id),
              refinement.isValid(for: recording.id, transcript: CloudTranscript(transcript), duration: recording.duration),
              !recording.analyses.contains(where: {
                  $0.sourceTranscriptID == transcript.id && $0.createdAt >= refinement.createdAt
              }) else {
            return false
        }

        // IDs remotos nunca podem fazer o SwiftData atualizar por unicidade
        // uma análise/item pertencente a outra reunião.
        let analysisID = refinement.analysis.id
        let itemIDs = refinement.analysis.items.map(\.id)
        var analyses = FetchDescriptor<MeetingAnalysis>(predicate: #Predicate { $0.id == analysisID })
        analyses.fetchLimit = 1
        var items = FetchDescriptor<AnalysisItem>(predicate: #Predicate { itemIDs.contains($0.id) })
        items.fetchLimit = 1
        guard try modelContext.fetch(analyses).isEmpty,
              try modelContext.fetch(items).isEmpty else { return false }

        let profile = ProcessingProfile(rawValue: refinement.profileRaw) ?? .quality
        let job = ProcessingJob(
            recording: recording,
            profile: profile,
            shouldPreferMac: true,
            type: .refinement
        )
        job.stateRaw = JobState.completed.rawValue
        job.completedAt = refinement.createdAt
        job.pipelineVersion = refinement.engineVersion
        recording.processingJobs.append(job)
        modelContext.insert(job)

        let analysis = MeetingAnalysis(
            summary: refinement.analysis.summary,
            sourceTranscriptID: transcript.id
        )
        analysis.id = refinement.analysis.id
        analysis.createdAt = refinement.createdAt
        analysis.configurationData = try? refinement.analysis.configuration.map { try JSONEncoder().encode($0) }
        analysis.recording = recording
        recording.analyses.append(analysis)
        modelContext.insert(analysis)
        for remoteItem in refinement.analysis.items {
            let kind = AnalysisItemKind(rawValue: remoteItem.kind) ?? .keyPoint
            let item = AnalysisItem(
                kind: kind,
                text: remoteItem.text,
                sourceTimestamp: remoteItem.sourceTimestamp,
                assignee: remoteItem.assignee,
                dueDate: remoteItem.dueDate
            )
            item.id = remoteItem.id
            item.organizerData = try remoteItem.organizer.map { try JSONEncoder.prometheusCloudEncoder.encode($0) }
            item.analysis = analysis
            analysis.items.append(item)
            modelContext.insert(item)
        }

        let result = ProcessingResult(
            kind: .refined,
            transcript: transcript.text,
            summary: refinement.analysis.summary,
            profile: profile
        )
        result.sourceTranscriptID = transcript.id
        result.createdAt = refinement.createdAt
        result.intelligenceEngineVersion = refinement.engineVersion
        result.pipelineVersion = refinement.engineVersion
        result.job = job
        job.results.append(result)
        let previousActiveResultID = recording.activeResultID
        recording.activeResultID = result.id
        modelContext.insert(result)
        do { try modelContext.save() }
        catch {
            recording.activeResultID = previousActiveResultID
            recording.analyses.removeAll { $0.id == analysis.id }
            recording.processingJobs.removeAll { $0.id == job.id }
            modelContext.delete(analysis)
            modelContext.delete(job)
            throw error
        }
        return true
    }

    /// Aceita apenas a renomeação de grupos já detectados. Não há permissão
    /// remota para criar/mesclar falantes ou mudar a autoria de trechos.
    private func apply(
        speakerEdits: CloudMacSpeakerEdits,
        to recording: Recording,
        in modelContext: ModelContext
    ) -> Bool {
        guard let transcript = recording.transcripts.max(by: { $0.createdAt < $1.createdAt }),
              transcript.id == speakerEdits.sourceTranscriptID,
              recording.lastCloudSpeakerEditID != speakerEdits.id else {
            return false
        }

        var changed = false
        for edit in speakerEdits.edits {
            guard let speaker = recording.speakers.first(where: { $0.id == edit.speakerID }) else { continue }
            let name = String(edit.displayName.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
            if speaker.displayName != name || !speaker.manuallyAdjusted {
                speaker.displayName = name
                speaker.manuallyAdjusted = true
                changed = true
            }
        }
        recording.lastCloudSpeakerEditID = speakerEdits.id
        try? modelContext.save()
        return changed
    }

    func syncPending(recordings: [Recording], in modelContext: ModelContext, enabled: Bool) async {
        await flushDeletions(in: modelContext, enabled: enabled)
        guard enabled else { return }
        await receiveMacRecordings(in: modelContext)
        let receivingError = incomingErrorMessage
        // A lista fornecida pelo View pode anteceder a importação acima.
        let current = (try? modelContext.fetch(FetchDescriptor<Recording>())) ?? recordings
        for recording in current {
            await syncIfNeeded(recording: recording, in: modelContext, enabled: enabled)
        }
        if let receivingError { latestErrorMessage = receivingError }
    }

    func receiveMacRecordings(in context: ModelContext) async {
        guard !isReceivingMacRecordings, !RecordingRecoveryManager.hasActiveCapture else { return }
        isReceivingMacRecordings = true
        defer { isReceivingMacRecordings = false }
        if let previous = incomingErrorMessage, latestErrorMessage == previous { latestErrorMessage = nil }
        incomingErrorMessage = nil
        do {
            for envelope in try await transport.incomingMacRecordings() {
                let id = envelope.recordingID
                guard (envelope.isValidMacCapture || envelope.restoredTransferManifest != nil), !deletedRecordingIDs.contains(id),
                      try await !deletionJournal.contains(id) else { continue }
                let descriptor = FetchDescriptor<Recording>(predicate: #Predicate { $0.id == id })
                if let existing = try context.fetch(descriptor).first, existing.hasOriginalAudio { continue }
                let transport = self.transport
                if let manifest = envelope.restoredTransferManifest {
                    let owner = context.container
                    defer { withExtendedLifetime(owner) {} }
                    let support = try restoredSupport ?? PhoneLibraryRestore.supportRoot()
                    let staging = PhoneLibraryRestore.stageRoot(support)
                    let received = try await LibraryRestoreTransferReceiver.receive(manifest, beneath: staging) { artifact, destination in
                        try await transport.downloadRestoredArtifact(artifact, envelope: envelope, to: destination)
                    }
                    defer { try? received.stage.discard(beneath: staging) }
                    guard !RecordingRecoveryManager.hasActiveCapture else { return }
                    let localDeletion = try await deletionJournal.contains(id), remoteDeletion = try await transport.isDeleted(id)
                    if localDeletion || remoteDeletion || deletedRecordingIDs.contains(id) {
                        try await deletionJournal.record(.init(recordingID: id, deletedAt: .now, artifactNames: manifest.artifacts.map(\.remoteName), localAudioPath: nil))
                        deletedRecordingIDs.insert(id); continue
                    }
                    _ = try await PhoneLibraryRestoreTransfer.adopt(received, in: context, support: support,
                        captureIsActive: { RecordingRecoveryManager.hasActiveCapture }, origin: envelope)
                    latestStatusMessage = "Reunião restaurada no Mac recebida com áudio e histórico completos."
                    continue
                }
                let url = try await inbox.receive(envelope) { destination in
                    try await transport.downloadMacAudio(envelope, to: destination)
                }
                guard !RecordingRecoveryManager.hasActiveCapture else { return }
                let locallyDeleted = try await deletionJournal.contains(id)
                let remotelyDeleted = try await transport.isDeleted(id)
                if deletedRecordingIDs.contains(id) || locallyDeleted || remotelyDeleted {
                    try await deletionJournal.record(.init(recordingID: id, deletedAt: .now,
                        artifactNames: ["audio.m4a"], localAudioPath: RecordingFileManager.persistentPath(for: url)))
                    deletedRecordingIDs.insert(id)
                    continue
                }
                _ = try PhoneMacRecordingAdoption.adopt(envelope, audioURL: url, in: context)
                latestStatusMessage = "Gravação do Mac recebida com áudio original."
            }
        } catch {
            incomingErrorMessage = "Recebimento do Mac pendente. \(error.localizedDescription)"
            latestErrorMessage = incomingErrorMessage
        }
    }

    /// IDs estáveis tornam a importação idempotente. Nenhum campo de captura,
    /// falante, análise ou activeResultID é modificado por este caminho.
    @discardableResult
    func acceptMacTranscription(_ version: CloudMacTranscription, recording: Recording,
                                audio: CloudAudioDescriptor, in context: ModelContext, profile: ProcessingProfile = .quality) throws -> Bool {
        guard recording.modelContext === context, recording.state == .completed,
              !deletedRecordingIDs.contains(recording.id), try !RecordingDeletionJournal.markerExists(recording.id) else { return false }
        let currentTranscript = recording.transcripts.max(by: { $0.createdAt < $1.createdAt })
        let sourceID = recording.cloudSourceEnvelopeData == nil ? currentTranscript?.id : recording.macOriginEnvelope?.transcript?.id
        guard (recording.cloudSourceEnvelopeData == nil || recording.macOriginEnvelope != nil),
              version.isValid(for: recording.id, audio: audio, transcriptID: sourceID) else { return false }
        let payload = try JSONEncoder.prometheusCloudEncoder.encode(version)
        guard payload.count <= CloudMacTranscription.maximumPayloadBytes else { return false }
        if let existing = recording.processingJobs.flatMap(\.results).first(where: { $0.id == version.id }) {
            // Permite reparar uma análise legada inválida, sem confiar nela
            // para leitura e sem trocar o texto/vozes/origem da versão salva.
            guard let stored = existing.macTranscriptionData, stored.count <= CloudMacTranscription.maximumPayloadBytes,
                  let previous = try? JSONDecoder.prometheusCloudDecoder.decode(CloudMacTranscription.self, from: stored),
                  (1...CloudMacTranscription.currentSchemaVersion).contains(previous.schemaVersion),
                  previous.transcript == version.transcript,
                  previous.speakers == version.speakers,
                  previous.sourceAudio == version.sourceAudio, previous.sourceTranscriptID == version.sourceTranscriptID,
                  previous.revisionID != version.revisionID, version.analysis != nil,
                  version.createdAt >= previous.createdAt else { return false }
            let oldPayload = existing.macTranscriptionData
            let oldSummary = existing.summary
            let oldEngine = existing.intelligenceEngineVersion
            existing.macTranscriptionData = payload
            existing.summary = version.analysis?.summary ?? ""
            existing.intelligenceEngineVersion = "Apple Foundation Models • Mac"
            do { try context.save() }
            catch {
                existing.macTranscriptionData = oldPayload
                existing.summary = oldSummary
                existing.intelligenceEngineVersion = oldEngine
                throw error
            }
            return true
        }
        let resultID = version.id
        guard try context.fetch(FetchDescriptor<ProcessingResult>(predicate: #Predicate { $0.id == resultID })).isEmpty else { return false }
        let job = ProcessingJob(recording: recording, profile: profile, shouldPreferMac: true, type: .refinement)
        job.stateRaw = JobState.completed.rawValue
        job.completedAt = version.createdAt
        job.pipelineVersion = version.speakers == nil ? "mac-transcription-v1" : "mac-transcription-with-speakers-v1"
        let result = ProcessingResult(kind: .refined, transcript: version.transcript.text, profile: profile)
        result.id = version.id
        result.createdAt = version.createdAt
        result.sourceTranscriptID = version.sourceTranscriptID
        result.transcriptionEngineVersion = version.transcript.engineVersion
        result.pipelineVersion = job.pipelineVersion
        result.macTranscriptionData = payload
        result.summary = version.analysis?.summary ?? ""
        result.intelligenceEngineVersion = version.analysis == nil ? nil : "Apple Foundation Models • Mac"
        result.job = job
        job.results.append(result)
        recording.processingJobs.append(job)
        context.insert(job)
        context.insert(result)
        do { try context.save() }
        catch {
            recording.processingJobs.removeAll { $0.id == job.id }
            context.delete(job)
            throw error
        }
        return true
    }
}
