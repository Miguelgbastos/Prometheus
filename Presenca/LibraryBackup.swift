import Foundation
import Darwin

nonisolated enum LibraryBackupError: LocalizedError {
    case empty, invalid, unsafeFile, audioUnavailable, sourceChanged, integrity, tooLarge, captureActive
    var errorDescription: String? {
        switch self {
        case .empty: "Não há reuniões nesta biblioteca para exportar."
        case .audioUnavailable: "Um áudio original não está disponível neste aparelho. Baixe os áudios antes de criar o backup completo, ou escolha exportar somente os textos. Nenhum backup parcial foi publicado."
        case .unsafeFile: "Um arquivo não pôde ser validado com segurança. Nenhum backup foi publicado."
        case .sourceChanged: "A biblioteca ou um arquivo mudou durante a preparação. Gere o backup novamente para incluir os dados atuais."
        case .integrity: "Um áudio não corresponde à sua verificação de integridade. O original foi preservado; nenhum backup foi publicado."
        case .tooLarge: "O backup excedeu o limite de tamanho suportado."
        case .captureActive: "Finalize a gravação antes de preparar o backup."
        case .invalid: "Não foi possível preparar um backup consistente. Nenhum original foi alterado."
        }
    }
}

/// Documento portátil, não um clone do sandbox. Não inclui caminhos, chaves,
/// recibos EventKit, claims CloudKit, perfis acústicos ou operações pendentes.
nonisolated struct LibraryBackupDocument: Codable, Sendable, Equatable {
    struct Analysis: Codable, Sendable, Equatable {
        let sourceTranscriptID: UUID?
        let createdAt: Date?
        let engineVersion: String?
        let value: CloudMeetingAnalysis
    }
    struct Result: Codable, Sendable, Equatable {
        let id: UUID
        let createdAt: Date
        let kind: String
        let sourceTranscriptID: UUID?
        let transcript: String
        let summary: String
        let profile: String?
    }
    let recordingID: UUID
    let title: String
    let createdAt: Date
    let startedAt: Date?
    let endedAt: Date?
    let duration: TimeInterval
    let timeZoneIdentifier: String?
    let notes: String
    let transcripts: [CloudTranscript]
    let speakers: [CloudSpeaker]
    let analyses: [Analysis]
    let results: [Result]
    let selectedTranscriptID: UUID?
    var macVersions: [CloudMacTranscription] = []
    var transcriptCompleteness: [String: Bool] = [:]

    var isValid: Bool {
        duration.isFinite && duration >= 0 && createdAt.timeIntervalSince1970.isFinite
            && Set(transcripts.map(\.id)).count == transcripts.count
            && Set(analyses.map { $0.value.id }).count == analyses.count
            && Set(results.map(\.id)).count == results.count
    }
}

nonisolated struct LibraryBackupInput: Sendable {
    struct Audio: Sendable {
        let relativeName: String
        let source: URL
        let allowedRoot: URL
        var checksum: String? = nil
        var expectedByteCount: Int64? = nil
    }
    let document: LibraryBackupDocument
    let audio: [Audio]
}

/// Opaque original sources: never executed, reencoded or treated as the
/// playback/transcription master. Format 2 prevents old restorers dropping them.
nonisolated enum LibraryBackupOriginals {
    static let extensions: Set<String> = ["m4a", "mp3", "wav", "aiff", "aif", "caf", "aac"]
    static func valid(_ path: String) -> Bool {
        if path == "originals/online-sources.mov" || path == "originals/import.json" { return true }
        return extensions.contains { path == "originals/source.\($0)" }
    }
    static func collected(in directory: URL, allowedRoot: URL, archived: Bool = false) throws -> [LibraryBackupInput.Audio] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: directory.path) else { return [] }
        let values = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else { throw LibraryBackupError.unsafeFile }
        var result: [LibraryBackupInput.Audio] = []
        let names: [String]
        if archived {
            names = try fm.contentsOfDirectory(atPath: directory.path).sorted()
            guard names.allSatisfy({ valid("originals/" + $0) }) else { throw LibraryBackupError.unsafeFile }
        } else {
            names = ["online-sources.mov", "import.json"] + extensions.sorted().map { "source." + $0 }
        }
        for name in names {
            let url = directory.appendingPathComponent(name)
            guard fm.fileExists(atPath: url.path) else { continue }
            let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard info.isRegularFile == true, info.isSymbolicLink != true, let size = info.fileSize, size > 0,
                  name != "import.json" || size <= 16 * 1_024 else { throw LibraryBackupError.unsafeFile }
            result.append(.init(relativeName: "originals/" + name, source: url, allowedRoot: allowedRoot,
                expectedByteCount: Int64(size)))
        }
        if let manifest = result.first(where: { $0.relativeName == "originals/import.json" }) {
            struct Source: Decodable { let sourceExtension: String; let sourceHash: String; let sourceBytes: Int64 }
            let source = try JSONDecoder().decode(Source.self, from: Data(contentsOf: manifest.source))
            guard extensions.contains(source.sourceExtension), source.sourceBytes > 0,
                  source.sourceHash.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil,
                  let index = result.firstIndex(where: { $0.relativeName == "originals/source." + source.sourceExtension }),
                  result[index].expectedByteCount == source.sourceBytes else { throw LibraryBackupError.integrity }
            let file = result[index]
            result[index] = .init(relativeName: file.relativeName, source: file.source, allowedRoot: file.allowedRoot,
                checksum: source.sourceHash, expectedByteCount: source.sourceBytes)
        }
        return result
    }
}

nonisolated struct LibraryBackupIndex: Codable, Sendable {
    struct Meeting: Codable, Sendable {
        let recordingID: UUID
        let documentPath: String
        let audioIncluded: Bool
    }
    let schemaVersion: Int
    let format: String
    let createdAt: Date
    let sourceDevice: String
    let includesAudio: Bool
    let meetings: [Meeting]
    let files: [PortableZipWriter.Receipt]
    let scope: String
}

nonisolated struct LibraryBackupProgress: Sendable, Equatable {
    let completedFiles: Int
    let totalFiles: Int
    let copiedAudioBytes: UInt64
}

/// Uma pasta exclusiva por exportação, publicação só após fechar o ZIP.
/// Nunca baixa áudio, executa IA ou modifica a biblioteca.
nonisolated enum LibraryBackupBuilder {
    static let directoryName = "LibraryBackups"
    static func defaultRoot() throws -> URL {
        try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent(directoryName, isDirectory: true)
    }
    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    static func build(_ inputs: [LibraryBackupInput], includeAudio: Bool, sourceDevice: String,
                      root: URL, progress: @Sendable (LibraryBackupProgress) -> Void = { _ in }) throws -> URL {
        guard !inputs.isEmpty else { throw LibraryBackupError.empty }
        guard Set(inputs.map { $0.document.recordingID }).count == inputs.count,
              inputs.allSatisfy({ $0.document.isValid }) else { throw LibraryBackupError.invalid }
        try Task.checkCancellation()
        let manager = FileManager.default
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        guard try root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else { throw LibraryBackupError.unsafeFile }
        var excluded = URLResourceValues()
        excluded.isExcludedFromBackup = true
        var managedRoot = root
        try managedRoot.setResourceValues(excluded)
        let directory = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        // mkdir é exclusivo: nunca adota/limpa uma pasta pré-existente.
        guard mkdir(directory.path, S_IRWXU) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        var published = false
        defer { if !published { try? manager.removeItem(at: directory) } }
        #if os(iOS)
        try manager.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: directory.path)
        #endif
        let staging = directory.appendingPathComponent("preparing.partial")
        let destination = directory.appendingPathComponent(includeAudio ? "Prometheus-backup.zip" : "Prometheus-textos.zip")
        let writer = try PortableZipWriter(url: staging)
        let encoder = encoder()
        var files: [PortableZipWriter.Receipt] = [], meetings: [LibraryBackupIndex.Meeting] = []
        let total = inputs.reduce(1) { $0 + 3 + (includeAudio ? $1.audio.count : 0) }
        var completed = 0, copied: UInt64 = 0
        for input in inputs.sorted(by: { $0.document.recordingID.uuidString < $1.document.recordingID.uuidString }) {
            try Task.checkCancellation()
            let prefix = "recordings/\(input.document.recordingID.uuidString.lowercased())/"
            let documentPath = prefix + "meeting.json"
            files.append(try writer.add(data: encoder.encode(input.document), path: documentPath)); completed += 1
            files.append(try writer.add(data: Data(readableTranscript(input.document).utf8), path: prefix + "transcripts.txt")); completed += 1
            files.append(try writer.add(data: Data(input.document.notes.utf8), path: prefix + "notes.txt")); completed += 1
            if includeAudio {
                guard !input.audio.isEmpty else { throw LibraryBackupError.audioUnavailable }
                for audio in input.audio {
                    guard PortableZipWriter.validPath(audio.relativeName) else { throw LibraryBackupError.unsafeFile }
                    let result = try writer.add(file: audio.source, path: prefix + audio.relativeName,
                        allowedRoot: audio.allowedRoot, expectedSHA256: audio.checksum, expectedByteCount: audio.expectedByteCount, onBytes: { bytes in
                            copied += bytes
                            progress(.init(completedFiles: completed, totalFiles: total, copiedAudioBytes: copied))
                        })
                    files.append(result); completed += 1
                    progress(.init(completedFiles: completed, totalFiles: total, copiedAudioBytes: copied))
                }
            }
            meetings.append(.init(recordingID: input.document.recordingID, documentPath: documentPath, audioIncluded: includeAudio))
            progress(.init(completedFiles: completed, totalFiles: total, copiedAudioBytes: copied))
        }
        let hasOriginals = includeAudio && inputs.contains { $0.audio.contains { LibraryBackupOriginals.valid($0.relativeName) } }
        let index = LibraryBackupIndex(schemaVersion: hasOriginals ? 2 : 1, format: "prometheus-portable-library", createdAt: .now,
            sourceDevice: sourceDevice, includesAudio: includeAudio, meetings: meetings, files: files,
            scope: "Fotografia dos dados disponíveis neste aparelho no início da exportação. Não inclui dados ainda não sincronizados de outros aparelhos, contas, permissões, filas operacionais ou perfis acústicos. Não é restauração automática do app.")
        _ = try writer.add(data: encoder.encode(index), path: "metadata.json")
        try writer.finish()
        try Task.checkCancellation()
        try manager.moveItem(at: staging, to: destination)
        published = true
        progress(.init(completedFiles: total, totalFiles: total, copiedAudioBytes: copied))
        return destination
    }

    static func discard(_ url: URL, root: URL) throws {
        let directory = url.deletingLastPathComponent()
        guard UUID(uuidString: directory.lastPathComponent) != nil,
              directory.deletingLastPathComponent().standardizedFileURL == root.standardizedFileURL,
              try directory.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else { throw LibraryBackupError.unsafeFile }
        try FileManager.default.removeItem(at: directory)
    }

    static func cleanup(root: URL, now: Date = .now) {
        guard root.lastPathComponent == directoryName,
              (try? root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
              let children = try? FileManager.default.contentsOfDirectory(at: root,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey]) else { return }
        for child in children {
            guard UUID(uuidString: child.lastPathComponent) != nil,
                  let values = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey]),
                  values.isDirectory == true, values.isSymbolicLink != true,
                  let date = values.contentModificationDate, now.timeIntervalSince(date) >= 86_400 else { continue }
            try? discard(child.appendingPathComponent("expired.zip"), root: root)
        }
    }

    static func storageUsage(root: URL) -> Int64 {
        guard root.lastPathComponent == directoryName,
              (try? root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
              let children = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isSymbolicLinkKey, .isDirectoryKey]) else { return 0 }
        var bytes: Int64 = 0
        for child in children {
            guard UUID(uuidString: child.lastPathComponent) != nil,
                  let directory = try? child.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey]),
                  directory.isSymbolicLink != true, directory.isDirectory == true,
                  let files = try? FileManager.default.contentsOfDirectory(at: child, includingPropertiesForKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey]) else { continue }
            for file in files {
                guard let values = try? file.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey]),
                      values.isSymbolicLink != true, values.isRegularFile == true, let size = values.fileSize, size >= 0 else { continue }
                guard Int64(size) <= Int64.max - bytes else { return .max }
                bytes += Int64(size)
            }
        }
        return bytes
    }

    private static func readableTranscript(_ document: LibraryBackupDocument) -> String {
        document.transcripts.map { transcript in
            "## \(transcript.engine) · \(transcript.languageIdentifier) · \(transcript.id.uuidString)\n\n\(transcript.text)\n"
        }.joined(separator: "\n")
    }
}
