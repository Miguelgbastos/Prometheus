import Foundation
import SwiftData

@MainActor
enum RecordingDraftPersistence {
    struct Outcome {
        let recording: Recording
        let inserted: Bool
    }

    enum Failure: LocalizedError {
        case audioUnavailable
        var errorDescription: String? {
            "O áudio desta captura está indisponível ou sem duração válida. Os arquivos de recuperação foram preservados."
        }
    }

    /// A consulta precisa ter sucesso antes da inserção. Em falha, o diário
    /// só poderá ser limpo por quem receber este resultado com sucesso.
    static func save(_ draft: RecordingDraft, title: String, in context: ModelContext,
                     commit: (() throws -> Void)? = nil) throws -> Outcome {
        let path = RecordingFileManager.persistentPath(for: draft.url)
        var descriptor = FetchDescriptor<Recording>()
        descriptor.includePendingChanges = false
        let recordings: [Recording]
        do { recordings = try context.fetch(descriptor) }
        catch {
            CaptureFailureDiagnostics.record(.libraryLookup, sessionID: draft.sessionID, error: error)
            throw error
        }
        if let existing = recordings.first(where: { $0.captureSessionID == draft.sessionID || $0.originalAudioPath == path }) {
            return Outcome(recording: existing, inserted: false)
        }
        guard draft.duration.isFinite, draft.duration > 0,
              FileManager.default.fileExists(atPath: draft.url.path),
              draft.isSegmentedCapture || (RecordingFileManager.duration(of: draft.url) ?? 0) > 0 else {
            let error = Failure.audioUnavailable
            CaptureFailureDiagnostics.record(.librarySave, sessionID: draft.sessionID, error: error)
            throw error
        }
        let recording = Recording(title: title, createdAt: draft.createdAt, duration: draft.duration,
                                  originalAudioPath: path, captureSessionID: draft.sessionID)
        recording.captureTimeZoneIdentifier = draft.timeZoneIdentifier
        let asset = RecordingFileManager.makeAsset(for: draft)
        asset.recording = recording
        recording.audioAsset = asset
        context.insert(recording)
        context.insert(asset)
        do {
            if let commit { try commit() } else { try context.save() }
        } catch {
            context.rollback()
            CaptureFailureDiagnostics.record(.librarySave, sessionID: draft.sessionID, error: error)
            throw error
        }
        return Outcome(recording: recording, inserted: true)
    }
}
