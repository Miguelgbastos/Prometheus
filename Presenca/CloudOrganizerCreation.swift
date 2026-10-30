import CloudKit
import Foundation

/// Reserva no mesmo pai da reunião, usando compare-and-swap. CloudKit e
/// EventKit não têm transação conjunta: uma reserva incerta nunca expira
/// automaticamente, pois repetir poderia criar um compromisso duplicado.
actor CloudOrganizerCreationStore: MeetingOrganizerCloudCoordinating {
    static let live = CloudOrganizerCreationStore(database: CKContainer(identifier: "iCloud.com.miguelbastos.prometheus.sync").privateCloudDatabase)
    private let database: any RecordingDeletionDatabase

    init(database: CKDatabase) { self.database = CloudKitRecordingDeletionDatabase(database) }
    init(store: any RecordingDeletionDatabase) { database = store }

    nonisolated struct Entry: Codable, Equatable, Sendable {
        let token: UUID
        var state: String
    }
    nonisolated struct Document: Codable, Equatable, Sendable {
        var schemaVersion = 1
        let recordingID: UUID
        var entries: [String: Entry] = [:]
        var isValid: Bool {
            schemaVersion == 1 && entries.count <= 2_000 && entries.allSatisfy { key, value in
                key.count == 64 && key.allSatisfy { $0.isHexDigit && !$0.isUppercase }
                    && ["reserved", "created", "uncertain"].contains(value.state)
            }
        }
    }

    func reserve(recordingID: UUID, keys: [String]) async throws -> MeetingOrganizerCreationClaim {
        guard !keys.isEmpty, keys.count <= 100, Set(keys).count == keys.count,
              keys.allSatisfy({ $0.count == 64 && $0.allSatisfy { $0.isHexDigit && !$0.isUppercase } }) else {
            throw MeetingOrganizerCreationError.invalid
        }
        let claim = MeetingOrganizerCreationClaim(recordingID: recordingID, token: UUID(), keys: keys)
        for _ in 0..<5 {
            try Task.checkCancellation()
            let (record, previous) = try await read(recordingID)
            var next = previous
            guard keys.allSatisfy({ previous.entries[$0] == nil }) else { throw MeetingOrganizerCreationError.alreadyHandled }
            for key in keys { next.entries[key] = .init(token: claim.token, state: "reserved") }
            guard next.isValid else { throw MeetingOrganizerCreationError.invalid }
            record["organizerReceipts"] = try JSONEncoder().encode(next) as NSData
            do { try await database.saveUnchanged(record); return claim }
            catch let error as CKError where error.code == .serverRecordChanged { continue }
        }
        throw MeetingOrganizerCreationError.unavailable
    }

    func finish(_ claim: MeetingOrganizerCreationClaim, outcome: MeetingOrganizerCreationOutcome) async throws {
        for _ in 0..<5 {
            let (record, previous) = try await read(claim.recordingID)
            var next = previous
            guard !claim.keys.isEmpty, claim.keys.allSatisfy({ previous.entries[$0]?.token == claim.token }) else {
                throw MeetingOrganizerCreationError.alreadyHandled
            }
            guard claim.keys.allSatisfy({ key in
                let state = previous.entries[key]?.state
                return state == "reserved" || (outcome != .cancelled && state == outcome.rawValue)
            }) else { throw MeetingOrganizerCreationError.alreadyHandled }
            for key in claim.keys {
                if outcome == .cancelled { next.entries.removeValue(forKey: key) }
                else { next.entries[key] = .init(token: claim.token, state: outcome.rawValue) }
            }
            guard next.isValid else { throw MeetingOrganizerCreationError.invalid }
            if next == previous { return }
            record["organizerReceipts"] = try JSONEncoder().encode(next) as NSData
            do { try await database.saveUnchanged(record); return }
            catch let error as CKError where error.code == .serverRecordChanged { continue }
        }
        throw MeetingOrganizerCreationError.unavailable
    }

    private func read(_ id: UUID) async throws -> (CKRecord, Document) {
        let record: CKRecord
        do { record = try await database.record(CloudRecordingDeletionTransport.parentID(id)) }
        catch let error as CKError where error.code == .unknownItem { throw MeetingOrganizerCreationError.unavailable }
        guard record["deletedAt"] == nil else { throw RecordingDeletionError.deleted }
        guard let data = record["envelope"] as? Data, data.count <= 1_048_576,
              let parent = try? JSONDecoder().decode(Parent.self, from: data), parent.recordingID == id else {
            throw MeetingOrganizerCreationError.invalid
        }
        guard let payload = record["organizerReceipts"] else { return (record, Document(recordingID: id)) }
        guard let raw = payload as? Data, raw.count <= 1_048_576,
              let document = try? JSONDecoder().decode(Document.self, from: raw), document.recordingID == id,
              document.isValid else { throw MeetingOrganizerCreationError.invalid }
        return (record, document)
    }

    private nonisolated struct Parent: Decodable { let recordingID: UUID }
}
