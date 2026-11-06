import CloudKit
import Foundation

/// Valor imutável capturado pelo alerta. Nunca consulta a seleção da tela
/// depois que SwiftUI dispensou a apresentação e limpou seu Binding.
nonisolated struct RecordingDeletionTarget: Sendable, Equatable, Identifiable {
    let id: UUID
    let title: String
}

nonisolated enum RecordingDeletionPresentation: Sendable, Equatable {
    case confirmation(RecordingDeletionTarget)
    case failure(String)
    case operationFailure(String)

    var title: String {
        switch self {
        case .confirmation: "Excluir gravação?"
        case .failure: "Não foi possível excluir"
        case .operationFailure: "Não foi possível concluir"
        }
    }
    var message: String {
        switch self {
        case .confirmation:
            "O áudio e os resultados serão excluídos do iCloud e dos aparelhos sincronizados. Não pode ser desfeito."
        case let .failure(message), let .operationFailure(message): message
        }
    }
}

nonisolated enum RecordingDeletionError: LocalizedError {
    case deleted, busy, unsafePath, invalidJournal, conflict
    var errorDescription: String? {
        switch self {
        case .deleted: "Esta reunião foi excluída em outro aparelho."
        case .busy: "Aguarde o processamento desta reunião terminar antes de excluir."
        case .unsafePath: "O arquivo da reunião não pôde ser removido com segurança."
        case .invalidJournal: "Não foi possível ler a fila de exclusões. Os dados foram preservados."
        case .conflict: "O iCloud está ocupado. A exclusão será tentada novamente."
        }
    }
}

/// Intenção permanente, independente do SwiftData. Nunca é inferida pela
/// ausência de uma reunião na biblioteca. Paths permanecem apenas no aparelho.
nonisolated struct RecordingDeletionEntry: Codable, Sendable, Equatable {
    var schemaVersion = 1
    let recordingID: UUID
    let deletedAt: Date
    var artifactNames: [String]
    var localAudioPath: String?
    var cloudAcknowledged = false
}

actor RecordingDeletionJournal {
    private let rootOverride: URL?
    init(root: URL? = nil) { rootOverride = root }

    nonisolated static func markerExists(_ id: UUID, root: URL? = nil) throws -> Bool {
        let directory = try root ?? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: false).appendingPathComponent("Prometheus/Deletions", isDirectory: true)
        return FileManager.default.fileExists(atPath: directory.appendingPathComponent("\(id.uuidString.lowercased()).json").path)
    }

    func contains(_ id: UUID) throws -> Bool {
        FileManager.default.fileExists(atPath: try fileURL(id).path)
    }

    func entries() throws -> [RecordingDeletionEntry] {
        let root = try directory()
        guard FileManager.default.fileExists(atPath: root.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }.map { url in
                guard let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent) else {
                    throw RecordingDeletionError.invalidJournal
                }
                guard let entry = try read(id) else { throw RecordingDeletionError.invalidJournal }
                return entry
            }
    }

    @discardableResult
    func record(_ entry: RecordingDeletionEntry) throws -> RecordingDeletionEntry {
        var next = entry
        if let previous = try read(entry.recordingID) {
            next = previous
            next.artifactNames = Array(Set(previous.artifactNames + entry.artifactNames)).sorted()
            next.localAudioPath = previous.localAudioPath ?? entry.localAudioPath
            if next.artifactNames != previous.artifactNames { next.cloudAcknowledged = false }
        }
        try save(next)
        return next
    }

    func acknowledge(_ id: UUID) throws {
        guard var entry = try read(id) else { return }
        entry.cloudAcknowledged = true
        try save(entry)
    }

    private func read(_ id: UUID) throws -> RecordingDeletionEntry? {
        let url = try fileURL(id)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let entry = try JSONDecoder.prometheusCloudDecoder.decode(RecordingDeletionEntry.self, from: Data(contentsOf: url))
        guard entry.schemaVersion == 1, entry.recordingID == id else { throw RecordingDeletionError.invalidJournal }
        return entry
    }

    private func save(_ entry: RecordingDeletionEntry) throws {
        let url = try fileURL(entry.recordingID)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder.prometheusCloudEncoder.encode(entry).write(to: url, options: .atomic)
    }
    private func directory() throws -> URL {
        try rootOverride ?? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: true).appendingPathComponent("Prometheus/Deletions", isDirectory: true)
    }
    private func fileURL(_ id: UUID) throws -> URL {
        try directory().appendingPathComponent("\(id.uuidString.lowercased()).json")
    }
}

/// Somente destinos explicitamente pertencentes à gravação, nunca uma raiz ou
/// um link simbólico. A ausência do arquivo torna a operação idempotente.
nonisolated enum RecordingDeletionFiles {
    static func remove(_ url: URL, beneath root: URL) throws {
        let root = root.standardizedFileURL
        let target = url.standardizedFileURL
        guard target.path.hasPrefix(root.path + "/") else { throw RecordingDeletionError.unsafePath }
        if FileManager.default.fileExists(atPath: root.path),
           try root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true {
            throw RecordingDeletionError.unsafePath
        }
        var current = target
        while current.path != root.path {
            if FileManager.default.fileExists(atPath: current.path),
               try current.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true {
                throw RecordingDeletionError.unsafePath
            }
            current.deleteLastPathComponent()
        }
        if FileManager.default.fileExists(atPath: target.path) { try FileManager.default.removeItem(at: target) }
    }
}

/// A lápide usa o MESMO registro da reunião e nunca é apagada. Escritores
/// antigos com changeTag obsoleto não podem substituir o marcador terminal.
nonisolated protocol RecordingDeletionDatabase: Sendable {
    func record(_ id: CKRecord.ID) async throws -> CKRecord
    func metadata(_ id: CKRecord.ID, keys: [String]) async throws -> CKRecord
    func saveUnchanged(_ record: CKRecord) async throws
    func remove(_ id: CKRecord.ID) async throws
}

extension RecordingDeletionDatabase {
    func metadata(_ id: CKRecord.ID, keys: [String]) async throws -> CKRecord { try await record(id) }
}

actor CloudKitRecordingDeletionDatabase: RecordingDeletionDatabase {
    private let database: CKDatabase
    init(_ database: CKDatabase) { self.database = database }
    func record(_ id: CKRecord.ID) async throws -> CKRecord { try await database.record(for: id) }
    func metadata(_ id: CKRecord.ID, keys: [String]) async throws -> CKRecord {
        let records = try await database.records(for: [id], desiredKeys: keys)
        guard let result = records[id] else { throw RecordingDeletionError.conflict }
        return try result.get()
    }
    func saveUnchanged(_ record: CKRecord) async throws {
        let result = try await database.modifyRecords(saving: [record], deleting: [],
            savePolicy: .ifServerRecordUnchanged, atomically: false)
        guard let saved = result.saveResults[record.recordID] else { throw RecordingDeletionError.conflict }
        _ = try saved.get()
    }
    func remove(_ id: CKRecord.ID) async throws { _ = try await database.deleteRecord(withID: id) }
}

actor CloudRecordingDeletionTransport {
    private let database: any RecordingDeletionDatabase
    init(database: CKDatabase) { self.database = CloudKitRecordingDeletionDatabase(database) }
    init(store: any RecordingDeletionDatabase) { database = store }

    static func parentID(_ id: UUID) -> CKRecord.ID {
        CKRecord.ID(recordName: "recording-\(id.uuidString.lowercased())")
    }
    static func artifactID(_ id: UUID, name: String) -> CKRecord.ID {
        let hex = name.utf8.map { String(format: "%02x", $0) }.joined()
        return CKRecord.ID(recordName: "artifact-\(id.uuidString.lowercased())-\(hex.isEmpty ? "audio" : hex)")
    }

    func isDeleted(_ id: UUID) async throws -> Bool {
        try await parent(id)?["deletedAt"] as? Date != nil
    }
    func requireLive(_ id: UUID, allowMissing: Bool = false) async throws {
        let record = try await parent(id)
        guard record?["deletedAt"] == nil, allowMissing || record != nil else { throw RecordingDeletionError.deleted }
    }

    /// CAS explícito; não usa changedKeys/allKeys, que ignorariam changeTag.
    func saveUnchanged(_ record: CKRecord) async throws {
        try await database.saveUnchanged(record)
    }

    func saveChild(_ record: CKRecord, recordingID: UUID, allowMissingParent: Bool = false) async throws {
        try await requireLive(recordingID, allowMissing: allowMissingParent)
        try await saveUnchanged(record)
        // Se a exclusão venceu durante o upload, remove também o envio tardio.
        if try await isDeleted(recordingID) {
            try await remove(record.recordID)
            throw RecordingDeletionError.deleted
        }
    }

    func delete(_ entry: RecordingDeletionEntry) async throws {
        var published: CKRecord?
        for _ in 0..<5 {
            let record = try await parent(entry.recordingID)
                ?? CKRecord(recordType: "PrometheusRecording", recordID: Self.parentID(entry.recordingID))
            var names = (record["deletedArtifactNames"] as? [String]) ?? []
            if let data = record["envelope"] as? Data {
                let envelope = try JSONDecoder.prometheusCloudDecoder.decode(CloudRecordingEnvelope.self, from: data)
                guard envelope.recordingID == entry.recordingID else { throw RecordingDeletionError.invalidJournal }
                names += envelope.audio.artifacts.map(\.remoteName)
                names += envelope.restoredArtifactNames
            }
            names += entry.artifactNames
            record["deletedAt"] = (record["deletedAt"] as? Date ?? entry.deletedAt) as NSDate
            record["deletedArtifactNames"] = Array(Set(names)).sorted() as NSArray
            record["envelope"] = nil
            record["meetingMetadata"] = nil
            record["organizerReceipts"] = nil
            record["updatedAt"] = Date() as NSDate
            do { try await saveUnchanged(record); published = record; break }
            catch let error as CKError where error.code == .serverRecordChanged { continue }
        }
        guard let published else { throw RecordingDeletionError.conflict }
        for name in (published["deletedArtifactNames"] as? [String]) ?? [] {
            try await remove(Self.artifactID(entry.recordingID, name: name))
        }
        for name in (published["processingResultIDs"] as? [String]) ?? [] {
            let prefixes = ["automatic-transcription-", "automatic-enrichment-"].map {
                $0 + entry.recordingID.uuidString.lowercased() + "-"
            }
            guard let prefix = prefixes.first(where: { name.hasPrefix($0) }),
                  UUID(uuidString: String(name.dropFirst(prefix.count))) != nil else {
                throw RecordingDeletionError.invalidJournal
            }
            try await remove(CKRecord.ID(recordName: name))
        }
        for prefix in ["refinement-", "speaker-edits-", "mac-transcription-", "processing-", "enrichment-"] {
            try await remove(CKRecord.ID(recordName: prefix + entry.recordingID.uuidString.lowercased()))
        }
    }

    private func parent(_ id: UUID) async throws -> CKRecord? {
        do { return try await database.record(Self.parentID(id)) }
        catch let error as CKError where error.code == .unknownItem { return nil }
    }
    private func remove(_ id: CKRecord.ID) async throws {
        do { try await database.remove(id) }
        catch let error as CKError where error.code == .unknownItem { return }
    }
}

/// A confirmação pertence ao banco privado ATUAL. Recibos locais, inclusive
/// de outra conta/ambiente, nunca provam presença remota. Não baixa CKAssets.
actor CloudRecordingPublicationVerifier {
    private let database: any RecordingDeletionDatabase
    init(database: CKDatabase) { self.database = CloudKitRecordingDeletionDatabase(database) }
    init(store: any RecordingDeletionDatabase) { database = store }

    func isPublished(_ envelope: CloudRecordingEnvelope) async throws -> Bool {
        let parentID = CloudRecordingDeletionTransport.parentID(envelope.recordingID)
        guard let parent = try await optional(parentID, keys: ["envelope", "deletedAt"]) else { return false }
        guard parent["deletedAt"] == nil else { throw RecordingDeletionError.deleted }
        guard let data = parent["envelope"] as? Data, data.count <= 1_048_576,
              let remote = try? JSONDecoder.prometheusCloudDecoder.decode(CloudRecordingEnvelope.self, from: data),
              remote.recordingID == envelope.recordingID, remote.audio == envelope.audio,
              remote.restoredTransferData == envelope.restoredTransferData else { return false }
        for artifact in envelope.restoredTransferManifest?.artifacts ?? envelope.audio.artifacts {
            guard let record = try await optional(CloudRecordingDeletionTransport.artifactID(envelope.recordingID, name: artifact.remoteName),
                    keys: ["recording", "remoteName", "checksum", "byteCount"]),
                  (record["recording"] as? CKRecord.Reference)?.recordID == parentID,
                  record["remoteName"] as? String == artifact.remoteName,
                  record["checksum"] as? String == artifact.checksum,
                  (record["byteCount"] as? NSNumber)?.int64Value == artifact.byteCount else { return false }
        }
        guard let catalog = try await optional(CKRecord.ID(recordName: "prometheus-library-v1"), keys: ["recordingIDs"]),
              (catalog["recordingIDs"] as? [String])?.contains(parentID.recordName) == true else { return false }
        // Exclusão concorrente permanece terminal, mesmo depois de ler o catálogo.
        guard let latest = try await optional(parentID, keys: ["deletedAt"]) else { return false }
        guard latest["deletedAt"] == nil else { throw RecordingDeletionError.deleted }
        return true
    }

    private func optional(_ id: CKRecord.ID, keys: [String]) async throws -> CKRecord? {
        do { return try await database.metadata(id, keys: keys) }
        catch let error as CKError where error.code == .unknownItem { return nil }
    }
}
