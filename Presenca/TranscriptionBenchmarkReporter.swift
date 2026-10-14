import Foundation

/// Relatório técnico local para validar o Apple Speech em reuniões reais.
/// Ele deliberadamente não contém identificador da reunião, caminho do áudio,
/// título, texto transcrito, nomes de participantes ou mensagens cruas do
/// sistema. Assim é possível comparar duração, idioma, cobertura e tempo de
/// execução sem criar uma cópia do conteúdo privado da reunião.
nonisolated enum TranscriptionBenchmarkReporter {
    static let schemaVersion = 1
    static let maximumStoredReports = 100

    enum Outcome: String, Codable, Sendable, Equatable {
        case completed
        case failed
        case cancelled
    }

    struct Report: Codable, Sendable, Equatable, Identifiable {
        let id: UUID
        let schemaVersion: Int
        let finishedAt: Date
        let outcome: Outcome
        let requestedLanguageIdentifier: String?
        let resolvedLanguageIdentifier: String?
        let profile: String
        let audioDurationSeconds: TimeInterval
        let elapsedProcessingSeconds: TimeInterval
        let expectedChunkCount: Int
        let completedChunkCount: Int
        let transcriptSegmentCount: Int
        let diarizationCompleted: Bool
        let transcriptionEngine: String?
        let failureDiagnostic: TranscriptionFailureDiagnostic?

        var coverage: Double {
            guard expectedChunkCount > 0 else { return 0 }
            return min(1, max(0, Double(completedChunkCount) / Double(expectedChunkCount)))
        }

        var realTimeFactor: Double? {
            guard audioDurationSeconds > 0, elapsedProcessingSeconds > 0 else { return nil }
            return elapsedProcessingSeconds / audioDurationSeconds
        }

        init(
            id: UUID = UUID(),
            finishedAt: Date = .now,
            outcome: Outcome,
            requestedLanguageIdentifier: String?,
            resolvedLanguageIdentifier: String?,
            profile: ProcessingProfile,
            audioDurationSeconds: TimeInterval,
            elapsedProcessingSeconds: TimeInterval,
            expectedChunkCount: Int,
            completedChunkCount: Int,
            transcriptSegmentCount: Int,
            diarizationCompleted: Bool,
            transcriptionEngine: String?,
            failureDiagnostic: TranscriptionFailureDiagnostic?
        ) {
            self.id = id
            self.schemaVersion = TranscriptionBenchmarkReporter.schemaVersion
            self.finishedAt = finishedAt
            self.outcome = outcome
            self.requestedLanguageIdentifier = requestedLanguageIdentifier
            self.resolvedLanguageIdentifier = resolvedLanguageIdentifier
            self.profile = profile.rawValue
            self.audioDurationSeconds = max(0, audioDurationSeconds)
            self.elapsedProcessingSeconds = max(0, elapsedProcessingSeconds)
            self.expectedChunkCount = max(0, expectedChunkCount)
            self.completedChunkCount = min(max(0, completedChunkCount), max(0, expectedChunkCount))
            self.transcriptSegmentCount = max(0, transcriptSegmentCount)
            self.diarizationCompleted = diarizationCompleted
            self.transcriptionEngine = transcriptionEngine
            self.failureDiagnostic = failureDiagnostic
        }
    }

    static func persist(_ report: Report, in directory: URL? = nil) throws -> URL {
        let destination: URL
        if let directory {
            destination = directory
        } else {
            destination = try reportsDirectory()
        }
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)

        let data = try encoded(report)
        let filename = "attempt-\(report.finishedAt.timeIntervalSince1970)-\(report.id.uuidString).json"
        let url = destination.appendingPathComponent(filename)
        try data.write(to: url, options: .atomic)
        try trimReports(in: destination)
        return url
    }

    static func encoded(_ report: Report) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(report)
    }

    static func reportsDirectory() throws -> URL {
        let root = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        return root
            .appendingPathComponent("TranscriptionDiagnostics", isDirectory: true)
            .appendingPathComponent("Benchmarks", isDirectory: true)
    }

    static func trimReports(
        in directory: URL,
        maximumCount: Int = maximumStoredReports
    ) throws {
        let urls = try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        )
        let sorted = urls.sorted {
            let lhs = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            let rhs = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            return lhs > rhs
        }
        for url in sorted.dropFirst(max(0, maximumCount)) {
            try FileManager.default.removeItem(at: url)
        }
    }
}
