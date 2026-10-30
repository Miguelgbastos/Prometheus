import CloudKit
import Foundation

nonisolated enum MeetingMetadataField: String, Codable, Sendable, CaseIterable, Identifiable {
    case title, notes
    var id: String { rawValue }
    var label: String { self == .title ? "Título" : "Notas" }
}

nonisolated struct MeetingMetadataValues: Codable, Sendable, Equatable {
    var title: String
    var notes: String
    var isValid: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && title.count <= 512 && notes.count <= 100_000
    }
    subscript(_ field: MeetingMetadataField) -> String {
        get { field == .title ? title : notes }
        set { if field == .title { title = newValue } else { notes = newValue } }
    }
}

nonisolated struct MeetingMetadataDocument: Codable, Sendable, Equatable {
    var schemaVersion = 1
    let recordingID: UUID
    var values: MeetingMetadataValues
    var titleVersion: UUID
    var notesVersion: UUID
    subscript(_ field: MeetingMetadataField) -> UUID {
        get { field == .title ? titleVersion : notesVersion }
        set { if field == .title { titleVersion = newValue } else { notesVersion = newValue } }
    }
}

nonisolated struct MeetingMetadataConflict: Codable, Sendable, Equatable {
    let remoteValue: String
    let remoteVersion: UUID
}

/// Estado confirmado localmente junto com os valores apresentados. Não usa
/// relógio do aparelho nem last-write-wins para resolver edições concorrentes.
nonisolated struct MeetingMetadataState: Codable, Sendable, Equatable {
    var schemaVersion = 1
    var baseline: MeetingMetadataValues
    var titleVersion: UUID?
    var notesVersion: UUID?
    var conflicts: [String: MeetingMetadataConflict] = [:]
    subscript(_ field: MeetingMetadataField) -> UUID? {
        get { field == .title ? titleVersion : notesVersion }
        set { if field == .title { titleVersion = newValue } else { notesVersion = newValue } }
    }
    var isValid: Bool {
        schemaVersion == 1 && baseline.isValid && conflicts.allSatisfy { key, conflict in
            guard let field = MeetingMetadataField(rawValue: key) else { return false }
            return field == .title
                ? !conflict.remoteValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && conflict.remoteValue.count <= 512
                : conflict.remoteValue.count <= 100_000
        }
    }

    mutating func resolve(_ field: MeetingMetadataField, keepLocal: Bool, local: inout MeetingMetadataValues) {
        guard let conflict = conflicts.removeValue(forKey: field.rawValue) else { return }
        baseline[field] = conflict.remoteValue
        self[field] = conflict.remoteVersion
        if !keepLocal { local[field] = conflict.remoteValue }
    }
}

nonisolated struct MeetingMetadataExchange: Sendable, Equatable {
    var local: MeetingMetadataValues
    var state: MeetingMetadataState
}

nonisolated enum MeetingMetadataMerge {
    static func apply(local: MeetingMetadataValues, state: MeetingMetadataState,
                      remote: inout MeetingMetadataDocument) -> MeetingMetadataExchange {
        var result = MeetingMetadataExchange(local: local, state: state)
        for field in MeetingMetadataField.allCases {
            let unchanged = local[field] == state.baseline[field]
            let converged = local[field] == remote.values[field]
            let baseIsCurrent = state[field].map { $0 == remote[field] } ?? (state.baseline[field] == remote.values[field])
            if unchanged || converged || baseIsCurrent {
                if !unchanged && !converged { remote.values[field] = local[field]; remote[field] = UUID() }
                result.local[field] = remote.values[field]
                result.state.baseline[field] = remote.values[field]
                result.state[field] = remote[field]
                result.state.conflicts.removeValue(forKey: field.rawValue)
            } else {
                result.state.conflicts[field.rawValue] = .init(remoteValue: remote.values[field], remoteVersion: remote[field])
            }
        }
        return result
    }
}

nonisolated enum MeetingMetadataError: LocalizedError {
    case invalid, conflict
    var errorDescription: String? {
        switch self {
        case .invalid: "As edições sincronizadas não puderam ser validadas. Os valores locais foram preservados."
        case .conflict: "A reunião mudou durante a sincronização. As edições locais foram preservadas para tentar novamente."
        }
    }
}

/// Apenas um campo adicional no pai já existente. CAS do mesmo registro faz
/// a lápide terminal vencer qualquer escritor atrasado. Nunca cria pais,
/// mexe no envelope de captura, reenvia áudio ou toca em resultados de IA.
actor CloudMeetingMetadataStore {
    private let database: any RecordingDeletionDatabase
    init(database: CKDatabase) { self.database = CloudKitRecordingDeletionDatabase(database) }
    init(store: any RecordingDeletionDatabase) { database = store }

    func exchange(recordingID: UUID, local: MeetingMetadataValues, state: MeetingMetadataState?,
                  initialBaseline: MeetingMetadataValues? = nil) async throws -> MeetingMetadataExchange? {
        guard local.isValid, state?.isValid ?? true, initialBaseline?.isValid ?? true else { throw MeetingMetadataError.invalid }
        for _ in 0..<5 {
            try Task.checkCancellation()
            let record: CKRecord
            do { record = try await database.record(CloudRecordingDeletionTransport.parentID(recordingID)) }
            catch let error as CKError where error.code == .unknownItem { return nil }
            guard record["deletedAt"] == nil else { throw RecordingDeletionError.deleted }
            guard let data = record["envelope"] as? Data, data.count <= 1_048_576 else { throw MeetingMetadataError.invalid }
            let parent = try JSONDecoder().decode(MetadataParent.self, from: data)
            guard parent.recordingID == recordingID, parent.values.isValid else { throw MeetingMetadataError.invalid }
            let previous: MeetingMetadataDocument?
            if let raw = record["meetingMetadata"] {
                guard let payload = raw as? Data, payload.count <= 1_048_576 else { throw MeetingMetadataError.invalid }
                previous = try JSONDecoder().decode(MeetingMetadataDocument.self, from: payload)
            } else { previous = nil }
            var remote = previous ?? MeetingMetadataDocument(recordingID: recordingID, values: parent.values,
                titleVersion: UUID(), notesVersion: UUID())
            guard remote.schemaVersion == 1, remote.recordingID == recordingID, remote.values.isValid else { throw MeetingMetadataError.invalid }
            let baseline = state ?? MeetingMetadataState(baseline: initialBaseline ?? parent.values)
            let result = MeetingMetadataMerge.apply(local: local, state: baseline, remote: &remote)
            if remote == previous { return result }
            record["meetingMetadata"] = try JSONEncoder().encode(remote) as NSData
            do { try await database.saveUnchanged(record); return result }
            catch let error as CKError where error.code == .serverRecordChanged { continue }
        }
        throw MeetingMetadataError.conflict
    }
}

private nonisolated struct MetadataParent: Decodable {
    let recordingID: UUID
    let title: String
    let notes: String
    var values: MeetingMetadataValues { .init(title: title, notes: notes) }
}
