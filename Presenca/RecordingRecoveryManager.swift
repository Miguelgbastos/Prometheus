import AVFAudio
import Foundation

/// Diário separado do banco da biblioteca para que um encerramento inesperado
/// nunca dependa de uma gravação SwiftData já concluída.
enum RecordingRecoveryManager {
    enum CapturePhase: String, Codable, Equatable {
        case recording
        case paused
        case interrupted
    }

    private struct Journal: Codable {
        let url: URL
        let createdAt: Date
        let sessionID: UUID?
        let phase: CapturePhase?
        let elapsed: TimeInterval?
        let lastLifecycleEvent: String?
        let timeZoneIdentifier: String?
    }

    static func saveJournal(
        for url: URL,
        createdAt: Date,
        sessionID: UUID? = nil,
        phase: CapturePhase? = nil,
        elapsed: TimeInterval? = nil,
        lifecycleEvent: String? = nil,
        timeZoneIdentifier: String? = TimeZone.current.identifier
    ) throws {
        guard let journalURL else { throw RecordingError.couldNotCreateRecoveryJournal }
        let journal = Journal(
            url: url,
            createdAt: createdAt,
            sessionID: sessionID,
            phase: phase,
            elapsed: elapsed,
            lastLifecycleEvent: lifecycleEvent,
            timeZoneIdentifier: timeZoneIdentifier
        )
        try JSONEncoder().encode(journal).write(to: journalURL, options: .atomic)
    }

    /// Atualiza apenas o checkpoint técnico da captura ativa. O diário não
    /// contém áudio, título ou transcrição; ele serve para preservar um único
    /// rascunho e diagnosticar uma interrupção inesperada.
    static func checkpoint(
        phase: CapturePhase,
        elapsed: TimeInterval,
        lifecycleEvent: String
    ) {
        guard let journal = currentJournal() else { return }
        try? saveJournal(
            for: journal.url,
            createdAt: journal.createdAt,
            sessionID: journal.sessionID,
            phase: phase,
            elapsed: max(0, elapsed),
            lifecycleEvent: lifecycleEvent,
            timeZoneIdentifier: journal.timeZoneIdentifier
        )
    }

    static func recoverableDraft() -> RecordingDraft? {
        guard let journalURL,
              let data = try? Data(contentsOf: journalURL),
              let journal = try? JSONDecoder().decode(Journal.self, from: data),
              FileManager.default.fileExists(atPath: journal.url.path) else {
            clearJournal()
            return nil
        }
        if M4AContinuationManifest.contains(journal.url),
           let manifest = try? M4AContinuationManifest.read(journal.url) {
            return RecordingDraft(url: journal.url, duration: manifest.measuredDuration(in: journal.url),
                createdAt: journal.createdAt, sessionID: manifest.sessionID, timeZoneIdentifier: journal.timeZoneIdentifier)
        }
        if let sessionID = journal.sessionID,
           let result = try? recoverSession(at: journal.url, sessionID: sessionID) {
            return RecordingDraft(
                url: journal.url,
                duration: result.timeline.duration,
                createdAt: journal.createdAt,
                timeline: result.timeline,
                sessionID: journal.sessionID ?? UUID(), timeZoneIdentifier: journal.timeZoneIdentifier
            )
        }
        guard !journal.url.hasDirectoryPath,
              ((try? journal.url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) > 0 else {
            return nil
        }
        let duration = (try? AVAudioPlayer(contentsOf: journal.url).duration) ?? 0
        return RecordingDraft(
            url: journal.url,
            duration: duration,
            createdAt: journal.createdAt,
            sessionID: journal.sessionID ?? UUID(), timeZoneIdentifier: journal.timeZoneIdentifier
        )
    }

    /// Enquanto este diário existir, uma captura local ainda tem prioridade
    /// sobre qualquer trabalho de transcrição em segundo plano.
    static var hasActiveCapture: Bool {
        guard let journal = currentJournal() else { return false }
        return FileManager.default.fileExists(atPath: journal.url.path)
    }
    static var captureTimeZoneIdentifier: String? { currentJournal()?.timeZoneIdentifier }

    static func clearJournal(matching url: URL? = nil) {
        guard let journalURL else { return }
        if let url,
           let data = try? Data(contentsOf: journalURL),
           let journal = try? JSONDecoder().decode(Journal.self, from: data),
           journal.url != url { return }
        try? FileManager.default.removeItem(at: journalURL)
    }

    private static func currentJournal() -> Journal? {
        guard let journalURL,
              let data = try? Data(contentsOf: journalURL),
              let journal = try? JSONDecoder().decode(Journal.self, from: data) else {
            return nil
        }
        return journal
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

/// A captura de áudio é o trabalho prioritário do aparelho. Processamentos
/// derivados podem ser retomados depois; uma gravação não pode ser recriada.
nonisolated enum RecordingPriorityPolicy {
    static func allowsProcessing(activeCapture: Bool) -> Bool {
        !activeCapture
    }
}

/// Uma captura recuperada precisa ser resolvida de forma explícita antes de
/// abrir outra. Isso evita que um crash pareça ter "reiniciado" a reunião e
/// mantém o arquivo original como a evidência prioritária.
nonisolated enum RecordingRecoveryPolicy {
    static func allowsNewCapture(hasRecoverableDraft: Bool) -> Bool {
        !hasRecoverableDraft
    }
}
