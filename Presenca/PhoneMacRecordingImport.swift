import AVFAudio
import CryptoKit
import Foundation
import SwiftData

nonisolated enum PhoneMacRecordingImportError: LocalizedError {
    case invalidEnvelope, invalidAudio, conflict
    var errorDescription: String? {
        switch self {
        case .invalidEnvelope: "Uma gravação do Mac possui metadados incompatíveis. Nenhum original foi alterado."
        case .invalidAudio: "O áudio recebido não confere com o original do Mac. O download será tentado novamente."
        case .conflict: "Uma gravação com esta identidade já existe. Os dados locais foram preservados."
        }
    }
}

nonisolated extension CloudRecordingEnvelope {
    /// Escopo inicial de entrada: somente AAC contínuo criado pelo gravador
    /// do Mac. Não aceita paths arbitrários, formatos futuros ou somas vagas.
    var isValidMacCapture: Bool {
        guard schemaVersion == Self.currentSchemaVersion, restoredTransferData == nil, originDevice == "mac",
              duration.isFinite, duration > 0, duration <= 604_800,
              createdAt.timeIntervalSince1970.isFinite, title.count <= 512, notes.count <= 100_000,
              captureSessionID != nil, transcript == nil, analysis == nil, (speakers ?? []).isEmpty,
              audio.format == "m4a", audio.duration == duration, audio.totalBytes > 0,
              audio.totalBytes <= 4 * 1_024 * 1_024 * 1_024, audio.artifacts.count == 1,
              let artifact = audio.artifacts.first, artifact.remoteName == "audio.m4a",
              artifact.byteCount == audio.totalBytes, let checksum = artifact.checksum,
              audio.checksum == checksum, checksum.count == 64,
              checksum.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return false }
        return true
    }
}

/// Arquivos verificados promovidos atomicamente a um nome determinístico.
/// Um retry reutiliza o mesmo original e jamais substitui bytes diferentes.
actor PhoneMacAudioInbox {
    private let rootOverride: URL?
    init(root: URL? = nil) { rootOverride = root }
    private func root() throws -> URL {
        try rootOverride ?? FileManager.default.url(for: .applicationSupportDirectory,
            in: .userDomainMask, appropriateFor: nil, create: true).appendingPathComponent("OriginalAudio", isDirectory: true)
    }
    func destination(for envelope: CloudRecordingEnvelope) throws -> URL {
        guard envelope.isValidMacCapture || envelope.restoredTransferManifest != nil else { throw PhoneMacRecordingImportError.invalidEnvelope }
        return try root().appendingPathComponent("mac-\(envelope.recordingID.uuidString.lowercased()).m4a")
    }
    func receive(_ envelope: CloudRecordingEnvelope,
                 download: @Sendable (URL) async throws -> Void) async throws -> URL {
        let destination = try destination(for: envelope)
        let root = try root()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        guard try root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
            throw PhoneMacRecordingImportError.conflict
        }
        if FileManager.default.fileExists(atPath: destination.path) {
            guard try matches(destination, envelope: envelope) else { throw PhoneMacRecordingImportError.conflict }
            return destination
        }
        let staged = root.appendingPathComponent(".incoming-\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: staged) }
        try await download(staged)
        try Task.checkCancellation()
        guard try matches(staged, envelope: envelope) else { throw PhoneMacRecordingImportError.invalidAudio }
        // Reentrância durante o download: a outra chamada pode ter concluído.
        if FileManager.default.fileExists(atPath: destination.path) {
            guard try matches(destination, envelope: envelope) else { throw PhoneMacRecordingImportError.conflict }
            return destination
        }
        try FileManager.default.moveItem(at: staged, to: destination)
        return destination
    }
    private func matches(_ url: URL, envelope: CloudRecordingEnvelope) throws -> Bool {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              (attributes[.size] as? NSNumber)?.int64Value == envelope.audio.totalBytes else { return false }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while let data = try handle.read(upToCount: 1_048_576), !data.isEmpty {
            try Task.checkCancellation(); hash.update(data: data)
        }
        guard hash.finalize().map({ String(format: "%02x", $0) }).joined() == envelope.audio.checksum else { return false }
        let player = try AVAudioPlayer(contentsOf: url)
        return player.duration.isFinite && player.duration > 0 && abs(player.duration - envelope.duration) <= 2
    }
}

extension Recording {
    var macOriginEnvelope: CloudRecordingEnvelope? {
        guard let data = cloudSourceEnvelopeData, data.count <= 1_048_576,
              let value = try? JSONDecoder.prometheusCloudDecoder.decode(CloudRecordingEnvelope.self, from: data),
              (value.isValidMacCapture || value.restoredTransferManifest != nil), value.recordingID == id, value.captureSessionID == captureSessionID,
              value.duration == duration, value.audio.checksum == audioAsset?.checksum,
              value.audio.totalBytes == audioAsset?.fileSize, value.audio.format == audioAsset?.format else { return nil }
        return value
    }
}

@MainActor enum PhoneMacRecordingAdoption {
    @discardableResult static func adopt(_ envelope: CloudRecordingEnvelope, audioURL: URL,
                                         in context: ModelContext) throws -> Recording {
        guard envelope.isValidMacCapture else { throw PhoneMacRecordingImportError.invalidEnvelope }
        let id = envelope.recordingID
        if let existing = try context.fetch(FetchDescriptor<Recording>(predicate: #Predicate { $0.id == id })).first {
            guard existing.macOriginEnvelope?.audio == envelope.audio else { throw PhoneMacRecordingImportError.conflict }
            if !existing.hasOriginalAudio {
                let path = existing.originalAudioPath
                let assetPath = existing.audioAsset?.relativeFilePath
                existing.originalAudioPath = RecordingFileManager.persistentPath(for: audioURL)
                existing.audioAsset?.relativeFilePath = existing.originalAudioPath
                do { try context.save() }
                catch {
                    existing.originalAudioPath = path
                    if let assetPath { existing.audioAsset?.relativeFilePath = assetPath }
                    throw error
                }
            }
            return existing // Nunca sobrescreve título/notas/resultado/edição local.
        }
        let session = envelope.captureSessionID
        guard try context.fetch(FetchDescriptor<Recording>(predicate: #Predicate { $0.captureSessionID == session })).isEmpty else {
            throw PhoneMacRecordingImportError.conflict
        }
        let recording = Recording(title: envelope.title, createdAt: envelope.createdAt, duration: envelope.duration,
            originalAudioPath: RecordingFileManager.persistentPath(for: audioURL), captureSessionID: envelope.captureSessionID)
        recording.id = id; recording.startedAt = envelope.startedAt; recording.endedAt = envelope.endedAt
        recording.captureTimeZoneIdentifier = envelope.timeZoneIdentifier
        recording.notes = envelope.notes; recording.detectedLanguageIdentifier = envelope.languageIdentifier
        recording.cloudSourceEnvelopeData = try JSONEncoder.prometheusCloudEncoder.encode(envelope)
        let asset = AudioAsset(relativeFilePath: recording.originalAudioPath, duration: envelope.duration,
            checksum: envelope.audio.checksum)
        asset.fileSize = envelope.audio.totalBytes; asset.cloudStatusRaw = CloudRecordingSyncState.synced.rawValue
        asset.recording = recording; recording.audioAsset = asset
        context.insert(recording); context.insert(asset)
        do { try context.save() }
        catch { context.delete(recording); throw error }
        return recording
    }
}
