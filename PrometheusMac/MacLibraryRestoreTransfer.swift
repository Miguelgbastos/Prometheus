import Foundation

extension MacLocalRecordingStore {
    /// Não publica nem autoriza uploads. Fotografia integral preparada a partir
    /// da cópia já restaurada, para validação do protocolo entre dispositivos.
    func prepareRestoredTransfer(_ id: UUID) async throws -> LibraryRestoreTransferOffer {
        guard let recording = try await recordings().first(where: { $0.envelope.id == id }),
              recording.envelope.state == "restored" else { throw LibraryRestoreTransferError.unsupported }
        let directory = recording.directory
        let worker = Task.detached(priority: .utility) {
        let url = directory.appendingPathComponent("restored-backup.json")
        _ = try LibraryRestoreTransferFiles.describe(url, name: "restored-backup.json", beneath: directory,
            maximumBytes: Int64(LibraryRestoreTransferManifest.maximumDocumentBytes))
        let raw = try Data(contentsOf: url)
        let document = try JSONDecoder.prometheusCloudDecoder.decode(LibraryBackupDocument.self, from: raw)
        var files = recording.envelope.audio.artifacts.map {
            LibraryRestoreTransferOffer.File(artifact: $0, source: directory.appendingPathComponent($0.remoteName), allowedRoot: directory)
        }
        let parts = directory.appendingPathComponent("parts", isDirectory: true)
        if FileManager.default.fileExists(atPath: parts.path) {
            try MacRestoreDocument.checkDirectory(parts)
            for name in try FileManager.default.contentsOfDirectory(atPath: parts.path).sorted() {
                let remote = "parts/\(name)"
                guard remote == "parts/aac-continuation.json" || LibraryRestoreTransferManifest.isPartName(remote) else {
                    throw LibraryRestoreTransferError.unsupported
                }
                let source = parts.appendingPathComponent(name)
                let artifact = try LibraryRestoreTransferFiles.describe(source, name: remote, beneath: directory)
                files.append(.init(artifact: artifact, source: source, allowedRoot: directory))
            }
        }
        for file in try LibraryBackupOriginals.collected(in: directory.appendingPathComponent("originals"), allowedRoot: directory, archived: true) {
            let artifact = try LibraryRestoreTransferFiles.describe(file.source, name: file.relativeName, beneath: directory)
            files.append(.init(artifact: artifact, source: file.source, allowedRoot: directory))
        }
        let offer = try LibraryRestoreTransferPlanner.prepare(document: document, audio: recording.envelope.audio, files: files)
        let metadata = CloudAudioArtifact(remoteName: "restored-backup.json", checksum: LibraryRestoreTransferFiles.digest(raw), byteCount: Int64(raw.count))
        let manifest = LibraryRestoreTransferManifest(schemaVersion: offer.manifest.schemaVersion,
            recordingID: id, audio: offer.manifest.audio, document: metadata, parts: offer.manifest.parts, originals: offer.manifest.originals)
        try manifest.validateDocument(document)
        return LibraryRestoreTransferOffer(manifest: manifest, documentData: raw, files: offer.files)
        }
        return try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
    }
    func restoredUploadEnvelope(_ id: UUID) async throws -> CloudRecordingEnvelope {
        let offer = try await prepareRestoredTransfer(id)
        guard let current = try await recordings().first(where: { $0.envelope.id == id }) else { throw LibraryRestoreTransferError.conflict }
        let envelope = try current.envelope.transferEnvelope(offer.manifest)
        try envelope.restoredTransferData!.write(to: current.directory.appendingPathComponent("restored-transfer-manifest.json"), options: .atomic)
        return envelope
    }
    func restoredUploadArtifactNames(_ id: UUID) throws -> [String] {
        let url = try directory(for: id).appendingPathComponent("restored-transfer-manifest.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        guard (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? .max) <= 512 * 1_024 else { throw LibraryRestoreTransferError.integrity }
        let manifest = try JSONDecoder.prometheusCloudDecoder.decode(LibraryRestoreTransferManifest.self, from: Data(contentsOf: url))
        try manifest.validate()
        guard manifest.recordingID == id else { throw LibraryRestoreTransferError.conflict }
        return manifest.artifacts.map(\.remoteName)
    }
}
