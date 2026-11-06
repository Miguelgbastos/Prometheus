import Foundation

nonisolated struct MacCaptureRecoveryIssue: Identifiable, Sendable {
    let id: UUID
    let title: String
    let createdAt: Date?
    let files: [String]
    let canRetry: Bool
    var hasAudioData: Bool = true
    var canArchiveEmpty: Bool = false
    var isArchived: Bool = false
}

extension MacLocalRecordingStore {
    private func recoveryFolder(_ id: UUID) throws -> URL {
        let base = try root().standardizedFileURL
        let folder = base.appendingPathComponent(id.uuidString.lowercased(), isDirectory: true)
        guard try base.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true,
              try folder.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey]).isSymbolicLink != true,
              try folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true,
              try !RecordingDeletionJournal.markerExists(id) else { throw MacCaptureError.invalidAudio }
        return folder
    }
    private func recoveryJSON(_ url: URL) throws -> Data {
        let info = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey])
        guard info.isSymbolicLink != true, info.isRegularFile == true,
              let size = info.fileSize, size <= CloudMacTranscription.maximumPayloadBytes else { throw MacCaptureError.invalidAudio }
        return try Data(contentsOf: url)
    }
    func recoveryIssues(includeArchived: Bool = false) throws -> [MacCaptureRecoveryIssue] {
        let base = try root()
        guard FileManager.default.fileExists(atPath: base.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: base, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]).compactMap { folder in
            guard let id = UUID(uuidString: folder.lastPathComponent),
                  let folder = try? recoveryFolder(id),
                  !FileManager.default.fileExists(atPath: folder.appendingPathComponent("restore-batch.txt").path) else { return nil }
            let archived = isArchivedEmptySession(id)
            guard includeArchived || !archived else { return nil }
            if let data = try? recoveryJSON(folder.appendingPathComponent("recording.json")),
               let envelope = try? JSONDecoder.prometheusCloudDecoder.decode(CloudRecordingEnvelope.self, from: data),
               envelope.id == id, envelope.schemaVersion == CloudRecordingEnvelope.currentSchemaVersion,
               envelope.duration.isFinite, envelope.duration > 0, envelope.audio.format == "m4a",
               envelope.audio.artifacts.count == 1, envelope.audio.artifacts.first?.remoteName == "audio.m4a" { return nil }
            let draft = (try? recoveryJSON(folder.appendingPathComponent("capture.json"))).flatMap {
                try? JSONDecoder.prometheusCloudDecoder.decode(MacCaptureDraft.self, from: $0)
            }
            let validDraft = draft.flatMap { $0.id == id ? $0 : nil }
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles])) ?? []
            let safeNames = files.filter { file in
                guard let info = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { return false }
                return info.isRegularFile == true && info.isSymbolicLink != true
            }.map(\.lastPathComponent).sorted()
            let hasAudioData = files.contains { file in
                guard ["audio.m4a", "online-sources.mov"].contains(file.lastPathComponent),
                      let info = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]) else { return false }
                return info.isRegularFile == true && info.isSymbolicLink != true && (info.fileSize ?? 0) > 0
            }
            return .init(id: id, title: validDraft?.title ?? "Sessão interrompida",
                         createdAt: validDraft?.createdAt, files: safeNames,
                         canRetry: validDraft != nil && hasAudioData, hasAudioData: hasAudioData,
                         canArchiveEmpty: (try? canArchiveEmptySession(id)) == true, isArchived: archived)
        }.sorted { ($0.createdAt ?? .distantPast) > ($1.createdAt ?? .distantPast) }
    }
    func recoverSession(_ id: UUID) async throws -> MacLocalRecording {
        guard try recoveryIssues().contains(where: { $0.id == id && $0.canRetry }) else { throw MacCaptureError.invalidAudio }
        let folder = try recoveryFolder(id)
        let draft = try JSONDecoder.prometheusCloudDecoder.decode(MacCaptureDraft.self, from: recoveryJSON(folder.appendingPathComponent("capture.json")))
        guard draft.id == id else { throw MacCaptureError.invalidAudio }
        let metadata = folder.appendingPathComponent("recording.json")
        var preserved: URL?
        if FileManager.default.fileExists(atPath: metadata.path) {
            _ = try recoveryJSON(metadata)
            let archive = folder.appendingPathComponent("recording-unreadable-\(UUID()).json")
            try FileManager.default.moveItem(at: metadata, to: archive); preserved = archive
        }
        do {
            let recovered = try await finish(draft)
            _ = try await recordings(recoverInterrupted: true)
            return recovered
        } catch {
            if let preserved, !FileManager.default.fileExists(atPath: metadata.path) {
                try? FileManager.default.moveItem(at: preserved, to: metadata)
            }
            throw error
        }
    }
    /// ZIP streaming da pasta própria: nenhuma tentativa de alterar áudio
    /// inválido. O usuário escolhe o destino pelo compartilhamento nativo.
    func recoveryArchive(_ id: UUID) throws -> URL {
        guard try recoveryIssues(includeArchived: true).contains(where: { $0.id == id }) else { throw MacCaptureError.invalidAudio }
        let folder = try recoveryFolder(id)
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent("PrometheusRecovery", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let archive = staging.appendingPathComponent("Recuperacao-\(id)-\(UUID()).zip")
        var complete = false
        defer { if !complete { try? FileManager.default.removeItem(at: archive) } }
        let writer = try PortableZipWriter(url: archive)
        guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey], options: [.skipsHiddenFiles]) else { throw MacCaptureError.invalidAudio }
        var count = 0
        for case let file as URL in files {
            try Task.checkCancellation()
            let info = try file.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey])
            guard info.isSymbolicLink != true else { throw LibraryBackupError.unsafeFile }
            guard info.isRegularFile == true else { continue }
            count += 1; guard count <= 4_096 else { throw MacCaptureError.invalidAudio }
            _ = try writer.add(file: file, path: String(file.path.dropFirst(folder.path.count + 1)), allowedRoot: folder, allowEmpty: true)
        }
        guard count > 0 else { throw MacCaptureError.invalidAudio }
        try writer.finish(); complete = true
        return archive
    }
    func discardRecoveryArchive(_ url: URL) {
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent("PrometheusRecovery").standardizedFileURL
        guard url.deletingLastPathComponent().standardizedFileURL == staging, url.pathExtension == "zip" else { return }
        try? FileManager.default.removeItem(at: url)
    }
}
