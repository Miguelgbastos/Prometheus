import Foundation

nonisolated struct MacTranscriptionPublication: Codable, Sendable {
    let version: CloudMacTranscription
    var needsUpload: Bool
}

/// Fila independente do checkpoint de reconhecimento. Uma falha de rede nunca
/// reinicia a IA, e uma confirmação antiga não limpa uma publicação nova.
actor MacTranscriptionDelivery {
    private let rootOverride: URL?
    private(set) var hasUnreadableEntries = false
    init(root: URL? = nil) { rootOverride = root }

    func entries() throws -> [MacTranscriptionPublication] {
        let root = try directory()
        hasUnreadableEntries = false
        var loaded: [MacTranscriptionPublication] = []
        for url in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            .filter({ $0.pathExtension == "json" }) {
            do {
                let entry = try JSONDecoder.prometheusCloudDecoder.decode(MacTranscriptionPublication.self, from: Data(contentsOf: url))
                if try !RecordingDeletionJournal.markerExists(entry.version.recordingID) { loaded.append(entry) }
            } catch {
                // Um arquivo inválido é preservado e não bloqueia outras reuniões.
                hasUnreadableEntries = true
            }
        }
        return loaded
    }

    @discardableResult
    func enqueue(_ version: CloudMacTranscription) throws -> Bool {
        guard try JSONEncoder.prometheusCloudEncoder.encode(version).count <= CloudMacTranscription.maximumPayloadBytes else {
            throw MacTranscriptionError.invalidCheckpoint
        }
        let url = try fileURL(version.recordingID)
        if FileManager.default.fileExists(atPath: url.path) {
            let existing = try JSONDecoder.prometheusCloudDecoder.decode(MacTranscriptionPublication.self, from: Data(contentsOf: url))
            guard (1...CloudMacTranscription.currentSchemaVersion).contains(existing.version.schemaVersion) else {
                throw MacTranscriptionError.invalidCheckpoint
            }
            if existing.version.id == version.id {
                guard existing.version.transcript == version.transcript,
                      existing.version.speakers == version.speakers,
                      existing.version.sourceAudio == version.sourceAudio,
                      existing.version.sourceTranscriptID == version.sourceTranscriptID else {
                    throw MacTranscriptionError.invalidCheckpoint
                }
                if existing.version.revisionID == version.revisionID { return existing.needsUpload }
                // Uma versão antiga sem análise não pode apagar o resumo pronto.
                if existing.version.analysis != nil && version.analysis == nil {
                    throw MacTranscriptionError.invalidCheckpoint
                }
            }
        }
        try save(MacTranscriptionPublication(version: version, needsUpload: true))
        return true
    }

    func acknowledge(_ version: CloudMacTranscription) throws {
        let url = try fileURL(version.recordingID)
        let entry = try JSONDecoder.prometheusCloudDecoder.decode(MacTranscriptionPublication.self, from: Data(contentsOf: url))
        guard entry.version.id == version.id, entry.version.revisionID == version.revisionID else { return }
        try save(MacTranscriptionPublication(version: entry.version, needsUpload: false))
    }

    private func save(_ entry: MacTranscriptionPublication) throws {
        let id = entry.version.recordingID
        guard try !RecordingDeletionJournal.markerExists(id) else { throw RecordingDeletionError.deleted }
        let url = try fileURL(id)
        try JSONEncoder.prometheusCloudEncoder.encode(entry).write(to: url, options: .atomic)
        if try RecordingDeletionJournal.markerExists(id) {
            try RecordingDeletionFiles.remove(url, beneath: url.deletingLastPathComponent())
            throw RecordingDeletionError.deleted
        }
    }

    private func fileURL(_ id: UUID) throws -> URL {
        try directory().appendingPathComponent("\(id.uuidString.lowercased()).json")
    }

    private func directory() throws -> URL {
        let root = try rootOverride ?? FileManager.default.url(for: .applicationSupportDirectory,
            in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("Prometheus/TranscriptionDelivery", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }
}
