import CloudKit
import Foundation

/// Pedido explícito do iPhone, válido apenas para o primeiro STT antes do
/// fallback. Não autoriza processamento de toda a biblioteca. O trabalhador
/// confere as condições da agenda antes e durante a execução no Mac.
nonisolated enum CloudMacWorkError: Error, Equatable { case stale, busy, invalidResult, sourceNotPublished }

/// O resultado automático usa um ID próprio por token, diferente do canal
/// manual. Um trabalhador atrasado só consegue escrever seu próprio asset;
/// o iPhone lê exclusivamente o asset referenciado pelo claim concluído CAS.
actor CloudAutomaticProcessingStore {
    private let database: any RecordingDeletionDatabase
    private let deletion: CloudRecordingDeletionTransport
    private let enrichment: Bool
    init(database: CKDatabase, enrichment: Bool = false) {
        self.enrichment = enrichment
        let store = CloudKitRecordingDeletionDatabase(database)
        self.database = store; deletion = CloudRecordingDeletionTransport(store: store)
    }
    init(store: any RecordingDeletionDatabase, enrichment: Bool = false) {
        self.enrichment = enrichment
        database = store; deletion = CloudRecordingDeletionTransport(store: store)
    }
    static func claimID(_ id: UUID) -> CKRecord.ID {
        .init(recordName: "processing-\(id.uuidString.lowercased())")
    }
    private func claimID(_ id: UUID) -> CKRecord.ID {
        enrichment ? .init(recordName: "enrichment-\(id.uuidString.lowercased())") : Self.claimID(id)
    }
    private func key(_ envelope: CloudRecordingEnvelope, now: Date) -> UUID? {
        enrichment ? envelope.enrichmentWorkKey() : envelope.automaticWorkKey(now: now)
    }
    private func deadline(_ envelope: CloudRecordingEnvelope) -> Date? {
        enrichment ? .distantFuture : envelope.macWorkRequest?.fallbackAt
    }
    private func optionalRecord(_ id: CKRecord.ID) async throws -> CKRecord? {
        do { return try await database.record(id) }
        catch let error as CKError where error.code == .unknownItem { return nil }
    }
    private func readLease(_ record: CKRecord) throws -> CloudMacWorkLease {
        guard let data = record["lease"] as? Data,
              let value = try? JSONDecoder.prometheusCloudDecoder.decode(CloudMacWorkLease.self, from: data),
              value.schemaVersion == 1, value.expiresAt.timeIntervalSince1970.isFinite else { throw CloudMacWorkError.stale }
        return value
    }
    private func requireCurrent(_ envelope: CloudRecordingEnvelope, key: UUID, now: Date) async throws -> CKRecord {
        guard let parent = try await optionalRecord(CloudRecordingDeletionTransport.parentID(envelope.recordingID)) else {
            throw CloudMacWorkError.sourceNotPublished
        }
        guard parent["deletedAt"] == nil, let data = parent["envelope"] as? Data,
              let current = try? JSONDecoder.prometheusCloudDecoder.decode(CloudRecordingEnvelope.self, from: data),
              current.recordingID == envelope.recordingID, self.key(current, now: now) == key else { throw CloudMacWorkError.stale }
        return parent
    }
    func acquire(_ envelope: CloudRecordingEnvelope, owner: UUID, now: Date = .now) async throws -> CloudMacWorkLease? {
        guard let key = key(envelope, now: now), let deadline = deadline(envelope) else { return nil }
        _ = try await requireCurrent(envelope, key: key, now: now)
        if enrichment, envelope.transcript == nil, envelope.originDevice != "mac" {
            guard let initial = try await optionalRecord(Self.claimID(envelope.recordingID)),
                  let request = envelope.macWorkRequest,
                  try readLease(initial).workKey == envelope.automaticWorkKey(now: min(now, request.fallbackAt.addingTimeInterval(-1))),
                  try readLease(initial).completedResult != nil else { return nil }
        }
        for _ in 0..<4 {
            let record = try await optionalRecord(claimID(envelope.recordingID))
                ?? CKRecord(recordType: "PrometheusProcessing", recordID: claimID(envelope.recordingID))
            if record["lease"] != nil {
                let previous = try readLease(record)
                guard previous.recordingID == envelope.recordingID else { throw CloudMacWorkError.stale }
                if previous.workKey == key, previous.completedResult != nil { return nil }
                if previous.expiresAt > now { return nil }
            }
            let lease = CloudMacWorkLease(recordingID: envelope.recordingID, workKey: key, owner: owner, token: UUID(),
                expiresAt: min(now.addingTimeInterval(90), deadline))
            record["lease"] = try JSONEncoder.prometheusCloudEncoder.encode(lease) as NSData
            do {
                try await deletion.saveChild(record, recordingID: envelope.recordingID)
                return lease
            } catch let error as CKError where error.code == .serverRecordChanged { continue }
        }
        return nil
    }
    func renew(_ lease: CloudMacWorkLease, envelope: CloudRecordingEnvelope, now: Date = .now) async throws -> CloudMacWorkLease {
        _ = try await requireCurrent(envelope, key: lease.workKey, now: now)
        let record = try await database.record(claimID(lease.recordingID))
        var current = try readLease(record)
        guard current.token == lease.token, current.owner == lease.owner, current.workKey == lease.workKey,
              current.expiresAt > now, current.completedResult == nil, let deadline = deadline(envelope) else { throw CloudMacWorkError.stale }
        current.expiresAt = min(now.addingTimeInterval(90), deadline)
        record["lease"] = try JSONEncoder.prometheusCloudEncoder.encode(current) as NSData
        try await deletion.saveChild(record, recordingID: lease.recordingID)
        return current
    }
    func release(_ lease: CloudMacWorkLease) async {
        do {
            let record = try await database.record(claimID(lease.recordingID))
            var current = try readLease(record)
            guard current.token == lease.token, current.completedResult == nil else { return }
            current.expiresAt = .distantPast
            record["lease"] = try JSONEncoder.prometheusCloudEncoder.encode(current) as NSData
            try await deletion.saveChild(record, recordingID: lease.recordingID)
        } catch { /* A expiração também libera uma sessão desconectada. */ }
    }
    func status(for envelope: CloudRecordingEnvelope) async throws -> CloudMacWorkLease? {
        guard let request = envelope.macWorkRequest,
              let key = key(envelope, now: min(Date(), request.fallbackAt.addingTimeInterval(-1))),
              let record = try await optionalRecord(claimID(envelope.recordingID)) else { return nil }
        let lease = try readLease(record)
        return lease.recordingID == envelope.recordingID && lease.workKey == key ? lease : nil
    }
    func complete(_ lease: CloudMacWorkLease, envelope: CloudRecordingEnvelope,
                  result: CloudMacTranscription, now: Date = .now) async throws {
        _ = try await requireCurrent(envelope, key: lease.workKey, now: now)
        guard result.isValid(for: envelope.recordingID, audio: envelope.audio, transcriptID: envelope.transcript?.id),
              enrichment ? (result.speakers != nil && result.analysis != nil) : (result.speakers == nil && result.analysis == nil)
        else { throw CloudMacWorkError.invalidResult }
        let record = try await database.record(claimID(lease.recordingID))
        var current = try readLease(record)
        guard current.token == lease.token, current.owner == lease.owner, current.workKey == lease.workKey,
              current.completedResult == nil, current.expiresAt > now else { throw CloudMacWorkError.stale }
        let resultName = "automatic-\(enrichment ? "enrichment" : "transcription")-\(lease.recordingID.uuidString.lowercased())-\(lease.token.uuidString.lowercased())"
        // Registra o asset para limpeza ANTES de enviá-lo. Esse registro não
        // altera o envelope da reunião e usa o mesmo CAS da lápide.
        var registered = false
        for _ in 0..<4 {
            let parent = try await requireCurrent(envelope, key: lease.workKey, now: now)
            var names = (parent["processingResultIDs"] as? [String]) ?? []
            guard names.count < 100 else { throw CloudMacWorkError.invalidResult }
            if !names.contains(resultName) { names.append(resultName) }
            parent["processingResultIDs"] = names as NSArray
            do { try await deletion.saveUnchanged(parent); registered = true; break }
            catch let error as CKError where error.code == .serverRecordChanged { continue }
        }
        guard registered else { throw CloudMacWorkError.stale }
        let data = try JSONEncoder.prometheusCloudEncoder.encode(result)
        guard data.count <= CloudMacTranscription.maximumPayloadBytes else { throw CloudMacWorkError.invalidResult }
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent("automatic-\(UUID()).json")
        try data.write(to: staging, options: .atomic)
        defer { try? FileManager.default.removeItem(at: staging) }
        let asset = CKRecord(recordType: "PrometheusAutomaticTranscription", recordID: .init(recordName: resultName))
        asset["transcription"] = CKAsset(fileURL: staging)
        asset["workKey"] = lease.workKey.uuidString as NSString
        try await deletion.saveChild(asset, recordingID: lease.recordingID)
        _ = try await requireCurrent(envelope, key: lease.workKey, now: .now)
        guard current.expiresAt > Date() else { throw CloudMacWorkError.stale }
        // Se a posse expirou/mudou durante o upload, o CAS impede que este
        // claim antigo aponte o iPhone para o resultado órfão.
        current.completedResult = resultName
        record["lease"] = try JSONEncoder.prometheusCloudEncoder.encode(current) as NSData
        try await deletion.saveChild(record, recordingID: lease.recordingID)
    }
    func completedResult(for envelope: CloudRecordingEnvelope) async throws -> CloudMacTranscription? {
        guard let request = envelope.macWorkRequest else { return nil }
        // Resultado concluído pode ser entregue depois do prazo se a origem
        // ainda é a mesma; a fonte/transcrição será revalidada pelo iPhone.
        let keyTime = min(Date(), request.fallbackAt.addingTimeInterval(-1))
        guard let key = key(envelope, now: keyTime),
              let record = try await optionalRecord(claimID(envelope.recordingID)) else { return nil }
        let lease = try readLease(record)
        guard lease.recordingID == envelope.recordingID, lease.workKey == key,
              let name = lease.completedResult,
              name == "automatic-\(enrichment ? "enrichment" : "transcription")-\(envelope.recordingID.uuidString.lowercased())-\(lease.token.uuidString.lowercased())" else { return nil }
        try await deletion.requireLive(envelope.recordingID)
        let result = try await database.record(.init(recordName: name))
        guard result["workKey"] as? String == key.uuidString,
              let url = (result["transcription"] as? CKAsset)?.fileURL,
              let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size <= CloudMacTranscription.maximumPayloadBytes else { throw CloudMacWorkError.invalidResult }
        let data = try Data(contentsOf: url)
        guard data.count <= CloudMacTranscription.maximumPayloadBytes else { throw CloudMacWorkError.invalidResult }
        return try JSONDecoder.prometheusCloudDecoder.decode(CloudMacTranscription.self, from: data)
    }
}
