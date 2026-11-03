import CryptoKit
import Darwin
import Foundation

nonisolated extension CloudRecordingEnvelope {
    var restoredTransferManifest: LibraryRestoreTransferManifest? {
        guard schemaVersion == 4, originDevice == "mac", state == "restored",
              transcript == nil, analysis == nil, (speakers ?? []).isEmpty, macWorkRequest == nil,
              captureSessionID == recordingID, let data = restoredTransferData, data.count <= 512 * 1_024,
              let manifest = try? JSONDecoder.prometheusCloudDecoder.decode(LibraryRestoreTransferManifest.self, from: data),
              (try? manifest.validate()) != nil, manifest.recordingID == recordingID,
              manifest.audio == audio, duration == audio.duration else { return nil }
        return manifest
    }
    func transferEnvelope(_ manifest: LibraryRestoreTransferManifest) throws -> CloudRecordingEnvelope {
        try manifest.validate()
        guard manifest.recordingID == recordingID, manifest.audio == audio else { throw LibraryRestoreTransferError.conflict }
        guard var object = try JSONSerialization.jsonObject(with: JSONEncoder.prometheusCloudEncoder.encode(self)) as? [String: Any] else {
            throw LibraryRestoreTransferError.unsupported
        }
        object["schemaVersion"] = 4; object["state"] = "restored"; object["originDevice"] = "mac"
        for key in ["transcript", "analysis", "speakers", "analysisSourceTranscriptID", "macWorkRequest"] { object.removeValue(forKey: key) }
        object["restoredTransferData"] = try JSONEncoder.prometheusCloudEncoder.encode(manifest).base64EncodedString()
        let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        guard data.count <= 1_048_576 else { throw LibraryRestoreTransferError.unsupported }
        let value = try JSONDecoder.prometheusCloudDecoder.decode(Self.self, from: data)
        guard value.restoredTransferManifest != nil else { throw LibraryRestoreTransferError.unsupported }
        return value
    }
}

nonisolated enum LibraryRestoreTransferError: LocalizedError {
    case unsupported, integrity, conflict
    var errorDescription: String? {
        switch self {
        case .unsupported: "A cópia restaurada usa um formato ou volume de dados ainda não suportado para transferência integral."
        case .integrity: "A transferência está incompleta ou não corresponde à sua verificação de integridade. Nenhuma reunião foi importada."
        case .conflict: "Esta identidade já existe com outra origem ou revisão. Os dados locais foram preservados."
        }
    }
}

/// Contrato independente do envelope de captura (somente áudio). Ainda não
/// habilita CloudKit: permite validar o handoff integral antes de publicá-lo.
/// Caminhos locais nunca são codificados; revisões identificam o manifesto.
nonisolated struct LibraryRestoreTransferManifest: Codable, Sendable, Equatable {
    static let maximumDocumentBytes = 16 * 1_024 * 1_024
    static let maximumAudioBytes: Int64 = 4 * 1_024 * 1_024 * 1_024
    var schemaVersion = 1
    let recordingID: UUID
    let audio: CloudAudioDescriptor
    let document: CloudAudioArtifact
    let parts: [CloudAudioArtifact]
    var originals: [CloudAudioArtifact]? = nil
    var artifacts: [CloudAudioArtifact] { audio.artifacts + [document] + parts + (originals ?? []) }
    var revisionID: UUID {
        // A codificação de valores validados é determinística; falha nunca
        // vira uma identidade aleatória nem autoriza importação.
        get throws { CloudMacTranscription.contentID(try JSONEncoder.prometheusCloudEncoder.encode(self)) }
    }
    func validate() throws {
        guard ((schemaVersion == 1 && (originals?.isEmpty ?? true)) || (schemaVersion == 2 && originals?.isEmpty == false)),
              audio.format == "m4a", audio.duration.isFinite,
              audio.duration > 0, audio.duration <= 604_800,
              audio.totalBytes > 0, audio.totalBytes <= Self.maximumAudioBytes,
              audio.artifacts.count == 1, let primary = audio.artifacts.first,
              primary.remoteName == "audio.m4a", primary.byteCount == audio.totalBytes,
              primary.checksum == audio.checksum,
              document.remoteName == "restored-backup.json", document.byteCount > 0,
              document.byteCount <= Self.maximumDocumentBytes, parts.count <= 1_001,
              Set(artifacts.map { $0.remoteName.lowercased() }).count == artifacts.count else {
            throw LibraryRestoreTransferError.unsupported
        }
        var partBytes: Int64 = 0
        for artifact in artifacts {
            guard artifact.byteCount > 0, artifact.byteCount <= Self.maximumAudioBytes,
                  let checksum = artifact.checksum, checksum.count == 64,
                  checksum.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
                throw LibraryRestoreTransferError.unsupported
            }
        }
        for part in parts {
            let name = part.remoteName
            guard name == "parts/aac-continuation.json" || Self.isPartName(name) else { throw LibraryRestoreTransferError.unsupported }
            guard name != "parts/aac-continuation.json" || part.byteCount <= 4 * 1_024 * 1_024 else { throw LibraryRestoreTransferError.unsupported }
            let sum = partBytes.addingReportingOverflow(part.byteCount)
            guard !sum.overflow, sum.partialValue <= Self.maximumAudioBytes else { throw LibraryRestoreTransferError.unsupported }
            partBytes = sum.partialValue
        }
        var originalBytes: Int64 = 0
        guard (originals?.count ?? 0) <= 9 else { throw LibraryRestoreTransferError.unsupported }
        for original in originals ?? [] {
            guard LibraryBackupOriginals.valid(original.remoteName),
                  original.remoteName != "originals/import.json" || original.byteCount <= 16 * 1_024 else {
                throw LibraryRestoreTransferError.unsupported
            }
            let sum = originalBytes.addingReportingOverflow(original.byteCount)
            guard !sum.overflow, sum.partialValue <= Self.maximumAudioBytes else { throw LibraryRestoreTransferError.unsupported }
            originalBytes = sum.partialValue
        }
        guard parts.isEmpty || parts.contains(where: { $0.remoteName == "parts/aac-continuation.json" }) else {
            throw LibraryRestoreTransferError.unsupported
        }
    }
    static func isPartName(_ name: String) -> Bool {
        guard name.hasPrefix("parts/part-"), name.hasSuffix(".m4a") else { return false }
        return UUID(uuidString: String(name.dropFirst(11).dropLast(4))) != nil
    }
    func validateParts(_ data: Data) throws {
        struct Index: Decodable { let partNames: [String] }
        guard let descriptor = parts.first(where: { $0.remoteName == "parts/aac-continuation.json" }),
              Int64(data.count) == descriptor.byteCount, LibraryRestoreTransferFiles.digest(data) == descriptor.checksum else {
            throw LibraryRestoreTransferError.integrity
        }
        let index = try JSONDecoder().decode(Index.self, from: data)
        guard Set(index.partNames).count == index.partNames.count,
              index.partNames.allSatisfy({ Self.isPartName("parts/" + $0) }),
              Set(parts.map(\.remoteName)) == Set(index.partNames.map { "parts/" + $0 }).union(["parts/aac-continuation.json"]) else {
            throw LibraryRestoreTransferError.integrity
        }
    }
    func validateDocument(_ value: LibraryBackupDocument) throws {
        try validate()
        guard value.isValid, value.recordingID == recordingID, value.duration == audio.duration,
              Set(value.speakers.map(\.id)).count == value.speakers.count,
              value.transcripts.allSatisfy({ value.transcriptCompleteness[$0.id.uuidString] != false }),
              Set(value.macVersions.map(\.id)).count == value.macVersions.count else { throw LibraryRestoreTransferError.unsupported }
        let transcripts = value.transcripts + value.macVersions.map(\.transcript)
        let transcriptIDs = Set(transcripts.map(\.id))
        let speakers = Set(value.speakers.map(\.id))
        guard value.selectedTranscriptID.map({ transcriptIDs.contains($0) }) ?? true,
              value.transcripts.allSatisfy({ $0.segments.allSatisfy({ $0.speakerID.map { speakers.contains($0) } ?? true }) }),
              value.results.allSatisfy({ ["initial", "refined"].contains($0.kind)
                && ($0.sourceTranscriptID.map { transcriptIDs.contains($0) } ?? true) }),
              value.macVersions.allSatisfy({ version in
                  version.isValid(for: recordingID, audio: audio, transcriptID: version.sourceTranscriptID)
                      && (version.sourceTranscriptID.map { transcriptIDs.contains($0) } ?? true)
                      && (value.transcripts.first(where: { $0.id == version.id }).map { version.hasOriginalContent($0) } ?? true)
              }) else { throw LibraryRestoreTransferError.unsupported }
        var count = value.speakers.count + value.results.count
        for transcript in transcripts {
            count += 1 + transcript.segments.count
            guard count <= 20_000, Set(transcript.segments.map(\.id)).count == transcript.segments.count else { throw LibraryRestoreTransferError.unsupported }
            var previous: Double = 0
            for segment in transcript.segments {
                guard segment.startTime.isFinite, segment.endTime.isFinite, segment.startTime >= previous,
                      segment.endTime >= segment.startTime, segment.endTime <= audio.duration + 2,
                      segment.confidence.map({ $0.isFinite && (0...1).contains($0) }) ?? true else { throw LibraryRestoreTransferError.unsupported }
                previous = segment.startTime
            }
        }
        for analysis in value.analyses {
            count += 1 + analysis.value.items.count
            guard count <= 20_000, let transcript = value.transcripts.first(where: { $0.id == analysis.sourceTranscriptID }),
                  analysis.value.isValid(for: transcript, duration: audio.duration) else { throw LibraryRestoreTransferError.unsupported }
        }
        for version in value.macVersions { count += version.analysis?.items.count ?? 0 }
        guard count <= 20_000 else { throw LibraryRestoreTransferError.unsupported }
    }
}

nonisolated struct LibraryRestoreTransferOffer: Sendable {
    struct File: Sendable {
        let artifact: CloudAudioArtifact
        let source: URL
        let allowedRoot: URL
    }
    let manifest: LibraryRestoreTransferManifest
    let documentData: Data
    let files: [File]
}

/// Preparação somente leitura. O áudio continua no arquivo original: não
/// duplica horas de gravação em ZIP nem carrega o áudio inteiro na memória.
nonisolated enum LibraryRestoreTransferPlanner {
    static func prepare(document: LibraryBackupDocument, audio: CloudAudioDescriptor,
                        files: [LibraryRestoreTransferOffer.File]) throws -> LibraryRestoreTransferOffer {
        let data = try LibraryBackupBuilder.encoder().encode(document)
        guard data.count <= LibraryRestoreTransferManifest.maximumDocumentBytes else { throw LibraryRestoreTransferError.unsupported }
        let metadata = CloudAudioArtifact(remoteName: "restored-backup.json", checksum: LibraryRestoreTransferFiles.digest(data), byteCount: Int64(data.count))
        let originals = files.map(\.artifact).filter { LibraryBackupOriginals.valid($0.remoteName) }.sorted { $0.remoteName < $1.remoteName }
        let manifest = LibraryRestoreTransferManifest(schemaVersion: originals.isEmpty ? 1 : 2,
            recordingID: document.recordingID, audio: audio, document: metadata,
            parts: files.map(\.artifact).filter { $0.remoteName != "audio.m4a" && !LibraryBackupOriginals.valid($0.remoteName) }.sorted { $0.remoteName < $1.remoteName },
            originals: originals.isEmpty ? nil : originals)
        try manifest.validateDocument(document)
        guard Set(files.map { $0.artifact.remoteName }) == Set((audio.artifacts + manifest.parts + (manifest.originals ?? [])).map(\.remoteName)),
              files.count == audio.artifacts.count + manifest.parts.count + (manifest.originals?.count ?? 0) else { throw LibraryRestoreTransferError.unsupported }
        for file in files { try LibraryRestoreTransferFiles.verify(file.source, artifact: file.artifact, beneath: file.allowedRoot) }
        if let index = files.first(where: { $0.artifact.remoteName == "parts/aac-continuation.json" }) {
            try manifest.validateParts(Data(contentsOf: index.source))
        }
        return .init(manifest: manifest, documentData: data, files: files)
    }
}

nonisolated enum LibraryRestoreTransferFiles {
    static func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    static func verify(_ url: URL, artifact: CloudAudioArtifact, beneath root: URL) throws {
        let actual = try describe(url, name: artifact.remoteName, beneath: root, maximumBytes: artifact.byteCount)
        guard actual == artifact else { throw LibraryRestoreTransferError.integrity }
    }
    static func describe(_ url: URL, name: String, beneath root: URL, maximumBytes: Int64 = LibraryRestoreTransferManifest.maximumAudioBytes) throws -> CloudAudioArtifact {
        let canonical = root.resolvingSymlinksInPath().standardizedFileURL.path
        guard try root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false,
              url.standardizedFileURL.path.hasPrefix(root.standardizedFileURL.path + "/"),
              url.resolvingSymlinksInPath().path.hasPrefix(canonical + "/") else { throw LibraryRestoreTransferError.integrity }
        var cursor = url
        while cursor.standardizedFileURL.path != root.standardizedFileURL.path {
            guard cursor.path != "/", try cursor.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else { throw LibraryRestoreTransferError.integrity }
            cursor.deleteLastPathComponent()
        }
        let descriptor = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { throw LibraryRestoreTransferError.integrity }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true); defer { try? handle.close() }
        var before = stat()
        guard fstat(descriptor, &before) == 0, before.st_mode & S_IFMT == S_IFREG,
              before.st_size > 0, before.st_size <= maximumBytes else { throw LibraryRestoreTransferError.integrity }
        var hash = SHA256(), count: Int64 = 0
        while let data = try handle.read(upToCount: 1_048_576), !data.isEmpty {
            try Task.checkCancellation(); count += Int64(data.count)
            guard count <= maximumBytes else { throw LibraryRestoreTransferError.integrity }
            hash.update(data: data)
        }
        var after = stat(), path = stat()
        guard fstat(descriptor, &after) == 0, lstat(url.path, &path) == 0,
              path.st_mode & S_IFMT == S_IFREG, before.st_dev == path.st_dev, before.st_ino == path.st_ino,
              count == before.st_size, after.st_size == before.st_size, path.st_size == before.st_size,
              after.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec, after.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec,
              after.st_ctimespec.tv_sec == before.st_ctimespec.tv_sec, after.st_ctimespec.tv_nsec == before.st_ctimespec.tv_nsec else {
            throw LibraryRestoreTransferError.integrity
        }
        return .init(remoteName: name, checksum: hash.finalize().map { String(format: "%02x", $0) }.joined(), byteCount: count)
    }
}

nonisolated struct VerifiedLibraryRestoreTransfer: Sendable {
    let manifest: LibraryRestoreTransferManifest
    let stage: LibraryBackupStage
    fileprivate init(manifest: LibraryRestoreTransferManifest, stage: LibraryBackupStage) { self.manifest = manifest; self.stage = stage }
}

/// Downloads isolados antes de qualquer escrita no domínio. A closure será
/// ligada ao transporte na próxima etapa; testes usam somente arquivos locais.
nonisolated enum LibraryRestoreTransferReceiver {
    static func receive(_ manifest: LibraryRestoreTransferManifest, beneath root: URL,
                        download: @Sendable (CloudAudioArtifact, URL) async throws -> Void) async throws -> VerifiedLibraryRestoreTransfer {
        try manifest.validate(); try Task.checkCancellation()
        let manager = FileManager.default
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        guard root.lastPathComponent == "LibraryRestoreStaging",
              try root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else { throw LibraryRestoreTransferError.integrity }
        let folder = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        guard mkdir(folder.path, S_IRWXU) == 0 else { throw LibraryRestoreTransferError.integrity }
        var success = false
        defer { if !success { try? manager.removeItem(at: folder) } }
        var protected = folder, values = URLResourceValues(); values.isExcludedFromBackup = true
        try protected.setResourceValues(values)
        #if os(iOS)
        try manager.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: folder.path)
        #endif
        let prefix = "recordings/\(manifest.recordingID.uuidString.lowercased())/"
        var receipts: [PortableZipWriter.Receipt] = []
        for artifact in manifest.artifacts {
            try Task.checkCancellation()
            let target = folder.appendingPathComponent(prefix + artifact.remoteName)
            try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try await download(artifact, target)
            try Task.checkCancellation()
            try LibraryRestoreTransferFiles.verify(target, artifact: artifact, beneath: folder)
            receipts.append(.init(path: prefix + artifact.remoteName, byteCount: UInt64(artifact.byteCount), sha256: artifact.checksum!))
        }
        let data = try Data(contentsOf: folder.appendingPathComponent(prefix + manifest.document.remoteName))
        let document = try JSONDecoder.prometheusCloudDecoder.decode(LibraryBackupDocument.self, from: data)
        try manifest.validateDocument(document)
        if !manifest.parts.isEmpty {
            try manifest.validateParts(Data(contentsOf: folder.appendingPathComponent(prefix + "parts/aac-continuation.json")))
        }
        // O commit de restauração já conhece meeting.json; conserva o formato
        // de staging existente, sem ensinar ao banco paths remotos arbitrários.
        let documentPath = prefix + "meeting.json"
        try data.write(to: folder.appendingPathComponent(documentPath), options: .withoutOverwriting)
        receipts.removeAll { $0.path == prefix + manifest.document.remoteName }
        receipts.append(.init(path: documentPath, byteCount: UInt64(data.count), sha256: manifest.document.checksum!))
        let meeting = LibraryBackupInspection.Meeting(id: document.recordingID, title: document.title, createdAt: document.createdAt,
            duration: document.duration, includesAudio: true, transcriptCount: document.transcripts.count + document.macVersions.count,
            resultCount: document.results.count + document.analyses.count)
        let inspection = LibraryBackupInspection(createdAt: document.createdAt, sourceDevice: "Mac · transferência restaurada",
            includesAudio: true, verifiedFileCount: receipts.count, audioBytes: UInt64(manifest.audio.totalBytes), meetings: [meeting])
        success = true
        return .init(manifest: manifest, stage: .init(directory: folder, inspection: inspection, documents: [document], files: receipts))
    }
}
