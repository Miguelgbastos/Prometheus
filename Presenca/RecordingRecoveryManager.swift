import AVFAudio
import Foundation

/// Diário separado do banco da biblioteca para que um encerramento inesperado
/// nunca dependa de uma gravação SwiftData já concluída.
enum RecordingRecoveryManager {
    private struct Journal: Codable {
        let url: URL
        let createdAt: Date
        let sessionID: UUID?
    }

    static func saveJournal(for url: URL, createdAt: Date, sessionID: UUID? = nil) throws {
        guard let journalURL else { throw RecordingError.couldNotCreateRecoveryJournal }
        try JSONEncoder().encode(Journal(url: url, createdAt: createdAt, sessionID: sessionID)).write(to: journalURL, options: .atomic)
    }

    static func recoverableDraft() -> RecordingDraft? {
        guard let journalURL,
              let data = try? Data(contentsOf: journalURL),
              let journal = try? JSONDecoder().decode(Journal.self, from: data),
              FileManager.default.fileExists(atPath: journal.url.path) else {
            clearJournal()
            return nil
        }
        if let sessionID = journal.sessionID,
           let result = try? recoverSession(at: journal.url, sessionID: sessionID) {
            return RecordingDraft(url: journal.url, duration: result.timeline.duration, createdAt: journal.createdAt, timeline: result.timeline)
        }
        guard !journal.url.hasDirectoryPath,
              ((try? journal.url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) > 0 else {
            return nil
        }
        let duration = (try? AVAudioPlayer(contentsOf: journal.url).duration) ?? 0
        return RecordingDraft(url: journal.url, duration: duration, createdAt: journal.createdAt)
    }

    static func clearJournal(matching url: URL? = nil) {
        guard let journalURL else { return }
        if let url,
           let data = try? Data(contentsOf: journalURL),
           let journal = try? JSONDecoder().decode(Journal.self, from: data),
           journal.url != url { return }
        try? FileManager.default.removeItem(at: journalURL)
    }

    /// Repara somente o índice manifest a partir de arquivos validados. A
    /// reconstrução do registro SwiftData será feita após os gates de captura.
    static func recoverSession(at directory: URL, sessionID: UUID) throws -> RecoveryScanResult {
        let result = try RecoveryScanner.scan(sessionDirectory: directory)
        if result.manifestNeedsRepair {
            try AtomicManifestWriter.write(
                CaptureManifest(
                    sessionID: sessionID,
                    sampleRate: result.timeline.sampleRate,
                    finalizedSegments: result.validSegments,
                    interruptions: result.interruptions
                ),
                to: directory.appendingPathComponent("manifest.json")
            )
        }
        return result
    }

    private static var journalURL: URL? {
        try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("active-recording.json")
    }
}
