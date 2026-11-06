import CloudKit
import Foundation

private actor PublicationDatabase: RecordingDeletionDatabase {
    private var records = [CKRecord.ID: CKRecord]()
    private var offline = false
    private var requestedKeys = [[String]]()
    func record(_ id: CKRecord.ID) throws -> CKRecord {
        if offline { throw URLError(.notConnectedToInternet) }
        guard let record = records[id] else { throw CKError(.unknownItem) }
        return record.copy() as! CKRecord
    }
    func metadata(_ id: CKRecord.ID, keys: [String]) async throws -> CKRecord {
        requestedKeys.append(keys)
        return try record(id)
    }
    func saveUnchanged(_ record: CKRecord) { records[record.recordID] = record.copy() as? CKRecord }
    func remove(_ id: CKRecord.ID) { records[id] = nil }
    func setOffline(_ value: Bool) { offline = value }
    func assetWasRequested() -> Bool { requestedKeys.contains { $0.contains("audio") } }
}

@MainActor enum CloudPublicationChecks {
    static func run() async throws {
        let db = PublicationDatabase(), verifier = CloudRecordingPublicationVerifier(store: db)
        let id = UUID(), hash = String(repeating: "a", count: 64)
        let audio = CloudAudioDescriptor(format: "m4a", totalBytes: 500, duration: 10, checksum: hash,
            artifacts: [.init(remoteName: "audio.m4a", checksum: hash, byteCount: 500)])
        let envelope = CloudRecordingEnvelope(schemaVersion: CloudRecordingEnvelope.currentSchemaVersion,
            recordingID: id, title: "Sintético", createdAt: .now, startedAt: nil, endedAt: nil,
            duration: 10, state: "saved", notes: "", languageIdentifier: "pt-BR", captureSessionID: id,
            audio: audio, transcript: nil, speakers: nil, analysis: nil)
        let parent = CKRecord(recordType: "PrometheusRecording", recordID: CloudRecordingDeletionTransport.parentID(id))
        parent["envelope"] = try JSONEncoder.prometheusCloudEncoder.encode(envelope) as NSData
        let artifact = CKRecord(recordType: "PrometheusAudioArtifact", recordID: CloudRecordingDeletionTransport.artifactID(id, name: "audio.m4a"))
        artifact["recording"] = CKRecord.Reference(recordID: parent.recordID, action: .none)
        artifact["remoteName"] = "audio.m4a" as NSString
        artifact["checksum"] = hash as NSString
        artifact["byteCount"] = 500 as NSNumber
        let catalog = CKRecord(recordType: "PrometheusLibrary", recordID: .init(recordName: "prometheus-library-v1"))
        catalog["recordingIDs"] = [parent.recordID.recordName] as NSArray
        var published = try await verifier.isPublished(envelope)
        precondition(!published)
        await db.saveUnchanged(parent)
        published = try await verifier.isPublished(envelope)
        precondition(!published, "Pai sem áudio não confirma sincronização")
        await db.saveUnchanged(artifact)
        published = try await verifier.isPublished(envelope)
        precondition(!published, "Pai sem catálogo não chega ao iPhone")
        await db.saveUnchanged(catalog)
        published = try await verifier.isPublished(envelope)
        precondition(published)
        artifact["checksum"] = "diferente" as NSString
        await db.saveUnchanged(artifact)
        published = try await verifier.isPublished(envelope)
        precondition(!published)
        await db.setOffline(true)
        do { _ = try await verifier.isPublished(envelope); preconditionFailure("Falha de rede tratada como ausência") }
        catch is URLError {}
        await db.setOffline(false)
        parent["deletedAt"] = Date() as NSDate
        await db.saveUnchanged(parent)
        do { _ = try await verifier.isPublished(envelope); preconditionFailure("Recriou gravação excluída") }
        catch RecordingDeletionError.deleted {}
        let downloadedAssets = await db.assetWasRequested()
        precondition(!downloadedAssets)
        print("PASS: remote publication requires parent, audio metadata and catalog; missing records, offline, tombstone, integrity mismatch; no audio download.")
    }
}
