import Foundation

/// Evidência local anterior a uma reidentificação. Não contém áudio nem
/// embeddings. Serve para recuperação sem transferir nomes por índice.
nonisolated struct DiarizationReviewSnapshot: Codable, Sendable, Equatable {
    struct Speaker: Codable, Sendable, Equatable {
        let id: UUID
        let displayName: String
        let localLabel: String
        let manuallyAdjusted: Bool
    }
    struct Assignment: Codable, Sendable, Equatable {
        let segmentID: UUID
        let speakerID: UUID?
        let startTime: Double
        let endTime: Double
    }
    var schemaVersion = 1
    let id: UUID
    let recordingID: UUID
    let transcriptID: UUID
    let createdAt: Date
    let previousAlgorithmVersion: Int?
    let speakers: [Speaker]
    let assignments: [Assignment]
}

nonisolated enum DiarizationReviewHistory {
    static func persist(_ snapshot: DiarizationReviewSnapshot, directory: URL? = nil) throws -> URL {
        let data = try JSONEncoder().encode(snapshot)
        let root = try directory ?? baseDirectory(create: true)
        let folder = root.appendingPathComponent(snapshot.recordingID.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("\(snapshot.id.uuidString).json")
        let staging = folder.appendingPathComponent(".snapshot-\(UUID().uuidString).tmp")
        defer { try? FileManager.default.removeItem(at: staging) }
        // Atomic staging + same-directory move avoids overwriting an older
        // snapshot. Data.WritingOptions.atomic and .withoutOverwriting cannot
        // be combined. Caller persists BEFORE mutating any SwiftData model.
        try data.write(to: staging, options: .atomic)
        try FileManager.default.moveItem(at: staging, to: url)
        return url
    }

    static func remove(recordingID: UUID, directory: URL? = nil) throws {
        let root = try directory ?? baseDirectory(create: false)
        let folder = root.appendingPathComponent(recordingID.uuidString, isDirectory: true)
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        try FileManager.default.removeItem(at: folder)
    }

    private static func baseDirectory(create: Bool) throws -> URL {
        try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: create)
            .appendingPathComponent("Prometheus/SpeakerReviewHistory", isDirectory: true)
    }
}
