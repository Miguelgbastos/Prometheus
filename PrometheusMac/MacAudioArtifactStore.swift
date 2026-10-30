import CryptoKit
import Foundation

nonisolated enum MacAudioImportError: Error, LocalizedError, Equatable {
    case invalidDescriptor
    case unsafePath
    case integrityMismatch
    case fileOperationFailed

    var errorDescription: String? {
        switch self {
        case .invalidDescriptor: "Os metadados do áudio no iCloud não são válidos. A cópia local foi preservada."
        case .unsafePath: "O destino do áudio não é seguro. Nenhum arquivo foi substituído."
        case .integrityMismatch: "A cópia recebida não confere com o áudio original. Tente baixar novamente."
        case .fileOperationFailed: "Não foi possível concluir a cópia do áudio. Verifique o espaço e tente novamente."
        }
    }
}

/// Só promove um arquivo temporário depois de conferir tamanho e SHA-256.
/// Executado pelo actor do importador, fora do MainActor da interface.
nonisolated struct MacAudioArtifactStore {
    typealias Committer = @Sendable (URL, URL, String) throws -> Void
    let directory: URL
    private let committer: Committer?

    init(directory: URL, committer: Committer? = nil) {
        self.directory = directory.standardizedFileURL
        self.committer = committer
    }

    static func validate(_ descriptor: CloudAudioDescriptor) throws {
        guard !descriptor.artifacts.isEmpty, descriptor.totalBytes > 0 else {
            throw MacAudioImportError.invalidDescriptor
        }
        var total: Int64 = 0
        var paths = Set<String>()
        for artifact in descriptor.artifacts {
            try validate(artifact)
            let path = artifact.remoteName.precomposedStringWithCanonicalMapping.lowercased()
            guard paths.insert(path).inserted else { throw MacAudioImportError.invalidDescriptor }
            let sum = total.addingReportingOverflow(artifact.byteCount)
            guard !sum.overflow else { throw MacAudioImportError.invalidDescriptor }
            total = sum.partialValue
        }
        guard total == descriptor.totalBytes else { throw MacAudioImportError.invalidDescriptor }
        // Evita colisões arquivo/diretório antes de baixar o primeiro asset.
        for path in paths {
            let parts = path.split(separator: "/")
            for length in 1..<parts.count {
                guard !paths.contains(parts.prefix(length).joined(separator: "/")) else {
                    throw MacAudioImportError.invalidDescriptor
                }
            }
        }
    }

    func matches(_ artifact: CloudAudioArtifact) throws -> Bool {
        let destination = try destination(for: artifact)
        guard try prepareParents(of: destination, create: false) else { return false }
        return try contentMatches(destination, artifact: artifact)
    }

    @discardableResult
    func install(from source: URL, artifact: CloudAudioArtifact) throws -> URL {
        try Task.checkCancellation()
        let destination = try destination(for: artifact)
        if try matches(artifact) { return destination }
        _ = try prepareParents(of: destination, create: true)
        try rejectNonRegularDestination(destination)

        let manager = FileManager.default
        let stagingDirectory = destination.deletingLastPathComponent()
            .appendingPathComponent(".download-\(UUID().uuidString).partial", isDirectory: true)
        do { try manager.createDirectory(at: stagingDirectory, withIntermediateDirectories: false) }
        catch { throw MacAudioImportError.fileOperationFailed }
        defer { try? manager.removeItem(at: stagingDirectory) }
        let staged = stagingDirectory.appendingPathComponent("payload")
        do {
            guard source.isFileURL,
                  try manager.attributesOfItem(atPath: source.path)[.type] as? FileAttributeType == .typeRegular else {
                throw MacAudioImportError.integrityMismatch
            }
            try manager.copyItem(at: source, to: staged)
        } catch let error as MacAudioImportError { throw error }
        catch { throw MacAudioImportError.fileOperationFailed }

        guard try contentMatches(staged, artifact: artifact) else { throw MacAudioImportError.integrityMismatch }
        try Task.checkCancellation()
        // Confere novamente os pais antes de promover a cópia verificada.
        _ = try prepareParents(of: destination, create: false)
        try rejectNonRegularDestination(destination)
        let backupName = ".previous-\(UUID().uuidString)"
        do {
            if let committer {
                try committer(destination, staged, backupName)
            } else if manager.fileExists(atPath: destination.path) {
                _ = try manager.replaceItemAt(destination, withItemAt: staged, backupItemName: backupName,
                    options: [.usingNewMetadataOnly, .withoutDeletingBackupItem])
            } else {
                try manager.moveItem(at: staged, to: destination)
            }
        } catch { throw MacAudioImportError.fileOperationFailed }
        return destination
    }

    private static func validate(_ artifact: CloudAudioArtifact) throws {
        guard artifact.byteCount > 0 else { throw MacAudioImportError.invalidDescriptor }
        if let checksum = artifact.checksum {
            guard checksum.utf8.count == 64, checksum.utf8.allSatisfy({
                (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
            }) else { throw MacAudioImportError.invalidDescriptor }
        }
        let parts = artifact.remoteName.split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.isEmpty, artifact.remoteName.utf8.count <= 1_024,
              parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && $0.utf8.count <= 255
                  && !$0.contains("\\") && !$0.unicodeScalars.contains(where: { $0.value == 0 }) }) else {
            throw MacAudioImportError.unsafePath
        }
    }

    private func destination(for artifact: CloudAudioArtifact) throws -> URL {
        guard directory.isFileURL else { throw MacAudioImportError.unsafePath }
        try Self.validate(artifact)
        return artifact.remoteName.split(separator: "/").reduce(directory) {
            $0.appendingPathComponent(String($1), isDirectory: false)
        }
    }

    /// Não segue links simbólicos nem usa um arquivo como pasta.
    private func prepareParents(of destination: URL, create: Bool) throws -> Bool {
        let relative = destination.deletingLastPathComponent().pathComponents.dropFirst(directory.pathComponents.count)
        var parents = [directory]
        for component in relative { parents.append(parents.last!.appendingPathComponent(component, isDirectory: true)) }
        for parent in parents {
            if let attributes = try? FileManager.default.attributesOfItem(atPath: parent.path) {
                guard attributes[.type] as? FileAttributeType == .typeDirectory else { throw MacAudioImportError.unsafePath }
            } else {
                guard create else { return false }
                do { try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false) }
                catch { throw MacAudioImportError.fileOperationFailed }
            }
        }
        return true
    }

    private func rejectNonRegularDestination(_ url: URL) throws {
        if let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
           attributes[.type] as? FileAttributeType != .typeRegular { throw MacAudioImportError.unsafePath }
    }

    private func contentMatches(_ url: URL, artifact: CloudAudioArtifact) throws -> Bool {
        try Task.checkCancellation()
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              (attributes[.size] as? NSNumber)?.int64Value == artifact.byteCount else { return false }
        // Envelopes antigos sem checksum continuam legíveis, somente por tamanho.
        guard let expected = artifact.checksum else { return true }
        let handle: FileHandle
        do { handle = try FileHandle(forReadingFrom: url) } catch { return false }
        defer { try? handle.close() }
        var digest = SHA256()
        do {
            while true {
                let finished = try autoreleasepool {
                    guard let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty else { return true }
                    try Task.checkCancellation()
                    digest.update(data: chunk)
                    return false
                }
                if finished { break }
            }
        } catch is CancellationError { throw CancellationError() }
        catch { return false }
        try Task.checkCancellation()
        return digest.finalize().map { String(format: "%02x", $0) }.joined() == expected.lowercased()
    }
}
