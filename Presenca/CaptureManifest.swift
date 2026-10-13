import Foundation

nonisolated struct CaptureManifest: Codable, Sendable, Equatable {
    static let currentSchemaVersion = 1

    let schemaVersion: Int
    let sessionID: UUID
    let sampleRate: Double
    let finalizedSegments: [AudioSegment]
    let interruptions: [AudioInterruption]
    let updatedAt: Date

    init(sessionID: UUID, sampleRate: Double, finalizedSegments: [AudioSegment], interruptions: [AudioInterruption] = [], updatedAt: Date = .now) {
        self.schemaVersion = Self.currentSchemaVersion
        self.sessionID = sessionID
        self.sampleRate = sampleRate
        self.finalizedSegments = finalizedSegments
        self.interruptions = interruptions
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, sessionID, sampleRate, finalizedSegments, interruptions, updatedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
        sessionID = try container.decode(UUID.self, forKey: .sessionID)
        sampleRate = try container.decode(Double.self, forKey: .sampleRate)
        finalizedSegments = try container.decode([AudioSegment].self, forKey: .finalizedSegments)
        interruptions = try container.decodeIfPresent([AudioInterruption].self, forKey: .interruptions) ?? []
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
    }
}

nonisolated enum AtomicManifestWriter {
    static func write(_ manifest: CaptureManifest, to destination: URL) throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        let temporary = destination.deletingLastPathComponent().appendingPathComponent("manifest.tmp")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(manifest)
        // O arquivo temporário é a única versão em mutação. Sincronizamos seu
        // conteúdo antes de trocar o manifesto visível para reduzir a janela
        // em que uma queda de energia poderia deixar metadados incompletos.
        try data.write(to: temporary)
        let handle = try FileHandle(forWritingTo: temporary)
        try handle.synchronize()
        try handle.close()

        if fileManager.fileExists(atPath: destination.path) {
            _ = try fileManager.replaceItemAt(destination, withItemAt: temporary, backupItemName: nil, options: .usingNewMetadataOnly)
        } else {
            try fileManager.moveItem(at: temporary, to: destination)
        }
    }

    static func read(from url: URL) throws -> CaptureManifest {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(CaptureManifest.self, from: Data(contentsOf: url))
    }
}
