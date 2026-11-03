#if os(iOS)
import Foundation
import SwiftData

@MainActor enum PhoneLibraryBackup {
    static func inputs(recordings: [Recording], includeAudio: Bool, supportRoot: URL? = nil) throws -> [LibraryBackupInput] {
        let support = try supportRoot ?? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
        return try recordings.map { recording in
            try Task.checkCancellation()
            guard recording.modelContext != nil else { throw LibraryBackupError.sourceChanged }
            let reading = MeetingVersionSelection.resolve(recording)
            let results = recording.processingJobs.flatMap(\.results)
            var alternatives: [CloudMacTranscription] = []
            for result in results where result.macTranscriptionData != nil {
                guard let value = result.macTranscription else { throw LibraryBackupError.invalid }
                alternatives.append(value)
            }
            let document = LibraryBackupDocument(recordingID: recording.id, title: recording.title,
                createdAt: recording.createdAt, startedAt: recording.startedAt, endedAt: recording.endedAt,
                duration: recording.duration, timeZoneIdentifier: recording.captureTimeZoneIdentifier, notes: recording.notes,
                transcripts: recording.transcripts.sorted { $0.createdAt < $1.createdAt }.map { CloudTranscript($0) },
                speakers: recording.speakers.sorted { $0.id.uuidString < $1.id.uuidString }.map { .init(id: $0.id, displayName: $0.displayName, localLabel: $0.localLabel, manuallyAdjusted: $0.manuallyAdjusted) },
                analyses: recording.analyses.sorted { $0.createdAt < $1.createdAt }.map {
                    .init(sourceTranscriptID: $0.sourceTranscriptID, createdAt: $0.createdAt,
                        engineVersion: nil, value: CloudMeetingAnalysis($0))
                }, results: results.sorted { $0.createdAt < $1.createdAt }.map {
                    .init(id: $0.id, createdAt: $0.createdAt, kind: $0.kindRaw, sourceTranscriptID: $0.sourceTranscriptID,
                        transcript: $0.transcript, summary: $0.summary, profile: $0.profileRaw)
                }, selectedTranscriptID: reading.transcript?.id, macVersions: alternatives.sorted { $0.revisionID.uuidString < $1.revisionID.uuidString })
            var audio: [LibraryBackupInput.Audio] = []
            if includeAudio {
                guard recording.hasOriginalAudio else { throw LibraryBackupError.audioUnavailable }
                let original = recording.originalAudioURL
                let audioRoot = support.appendingPathComponent("OriginalAudio", isDirectory: true)
                let parent = original.deletingLastPathComponent().resolvingSymlinksInPath()
                let importedRoot = support.appendingPathComponent("ImportedAudio").resolvingSymlinksInPath()
                let imported = parent.deletingLastPathComponent() == importedRoot && UUID(uuidString: parent.lastPathComponent) != nil
                guard (parent == audioRoot.resolvingSymlinksInPath() || imported),
                      original.pathExtension == "m4a" else { throw LibraryBackupError.unsafeFile }
                let allowedRoot = imported ? parent : audioRoot
                audio.append(.init(relativeName: "audio.m4a", source: original, allowedRoot: allowedRoot,
                    checksum: recording.audioAsset?.checksum, expectedByteCount: recording.audioAsset?.fileSize))
                if imported { audio += try LibraryBackupOriginals.collected(in: parent, allowedRoot: parent) }
                audio += try LibraryBackupOriginals.collected(in: original.appendingPathExtension("originals"),
                    allowedRoot: allowedRoot, archived: true)
                let parts = original.appendingPathExtension("parts")
                if FileManager.default.fileExists(atPath: parts.path) {
                    // Mantém também os AAC imutáveis de uma sessão retomada.
                    let manifest = try M4AContinuationManifest.read(parts)
                    audio.append(.init(relativeName: "parts/aac-continuation.json", source: parts.appendingPathComponent(M4AContinuationManifest.fileName), allowedRoot: audioRoot))
                    for name in manifest.partNames where FileManager.default.fileExists(atPath: parts.appendingPathComponent(name).path) {
                        audio.append(.init(relativeName: "parts/" + name, source: parts.appendingPathComponent(name), allowedRoot: audioRoot))
                    }
                }
            }
            return .init(document: document, audio: audio)
        }
    }
}
#endif
