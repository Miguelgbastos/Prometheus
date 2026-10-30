import CloudKit
import Foundation
#if canImport(UIKit)
@testable import Prometheus
#endif

/// Banco CAS sintético compartilhado pelos testes iPhone e Mac. Nunca cria
/// CKContainer, arquivos de áudio ou conexão com a conta iCloud da pessoa.
nonisolated struct MetadataTestDatabase: RecordingDeletionDatabase {
    private let storage = MetadataTestStorage()
    func install(_ record: CKRecord) async { await storage.install(record) }
    func saveCount() async -> Int { await storage.saveCount() }
    func race(_ document: MeetingMetadataDocument) async { await storage.race(document) }
    func deleteDuringNextSave() async { await storage.deleteDuringNextSave() }
    func loseNextAcknowledgement() async { await storage.loseNextAcknowledgement() }
    func record(_ id: CKRecord.ID) async throws -> CKRecord { try await storage.record(id) }
    func saveUnchanged(_ record: CKRecord) async throws { try await storage.saveUnchanged(record) }
    func remove(_ id: CKRecord.ID) async { await storage.remove(id) }
}

private actor MetadataTestStorage {
    init() {}
    private var records: [CKRecord.ID: CKRecord] = [:]
    private var racedDocument: MeetingMetadataDocument?
    private var deleteOnSave = false
    private var ambiguousSave = false
    private var saves = 0
    func install(_ record: CKRecord) { records[record.recordID] = record.copy() as? CKRecord }
    func saveCount() -> Int { saves }
    func race(_ document: MeetingMetadataDocument) { racedDocument = document }
    func deleteDuringNextSave() { deleteOnSave = true }
    func loseNextAcknowledgement() { ambiguousSave = true }
    func record(_ id: CKRecord.ID) throws -> CKRecord {
        guard let value = records[id] else { throw CKError(.unknownItem) }
        return value.copy() as! CKRecord
    }
    func saveUnchanged(_ record: CKRecord) throws {
        saves += 1
        if let document = racedDocument {
            racedDocument = nil
            let current = records[record.recordID]!.copy() as! CKRecord
            current["meetingMetadata"] = try JSONEncoder().encode(document) as NSData
            current["fixtureRevision"] = ((current["fixtureRevision"] as? Int ?? 0) + 1) as NSNumber
            records[record.recordID] = current
        }
        if deleteOnSave {
            deleteOnSave = false
            let current = records[record.recordID]!.copy() as! CKRecord
            current["deletedAt"] = Date() as NSDate
            current["envelope"] = nil; current["meetingMetadata"] = nil
            current["fixtureRevision"] = ((current["fixtureRevision"] as? Int ?? 0) + 1) as NSNumber
            records[record.recordID] = current
        }
        if let previous = records[record.recordID], previous["fixtureRevision"] as? Int != record["fixtureRevision"] as? Int {
            throw CKError(.serverRecordChanged)
        }
        let copy = record.copy() as! CKRecord
        copy["fixtureRevision"] = ((copy["fixtureRevision"] as? Int ?? 0) + 1) as NSNumber
        records[record.recordID] = copy
        if ambiguousSave { ambiguousSave = false; throw URLError(.networkConnectionLost) }
    }
    func remove(_ id: CKRecord.ID) { records.removeValue(forKey: id) }
}

nonisolated enum MetadataTestFixture {
    static let original = MeetingMetadataValues(title: "Reunião sintética", notes: "Notas originais")
    static func parent(_ id: UUID, values: MeetingMetadataValues = original) throws -> CKRecord {
        let record = CKRecord(recordType: "PrometheusRecording", recordID: CloudRecordingDeletionTransport.parentID(id))
        record["envelope"] = try JSONEncoder().encode(["recordingID": id.uuidString, "title": values.title, "notes": values.notes]) as NSData
        record["unchangedAudio"] = Data([1, 2, 3]) as NSData
        return record
    }
}
