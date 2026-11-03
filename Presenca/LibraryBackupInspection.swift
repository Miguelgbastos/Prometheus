import Foundation
import CryptoKit
import Darwin

nonisolated enum LibraryBackupInspectionError: LocalizedError {
    case unsupported, damaged, limit, changed, audioMissing
    var errorDescription: String? {
        switch self {
        case .unsupported: "Este arquivo não é um backup ZIP64 do Prometheus no formato suportado. Não foi importado."
        case .damaged: "O backup está incompleto, foi alterado ou contém arquivos inconsistentes. Nada foi importado."
        case .limit: "O backup excede os limites de verificação desta versão. Nada foi importado."
        case .changed: "O arquivo mudou durante a verificação. Selecione uma cópia estável e tente novamente."
        case .audioMissing: "O ZIP não contém os áudios. Ele pode ser verificado, mas esta versão ainda não restaura backups somente de textos."
        }
    }
}

nonisolated struct LibraryBackupInspection: Sendable, Equatable {
    struct Meeting: Identifiable, Sendable, Equatable {
        let id: UUID
        let title: String
        let createdAt: Date
        let duration: TimeInterval
        let includesAudio: Bool
        let transcriptCount: Int
        let resultCount: Int
    }
    let createdAt: Date
    let sourceDevice: String
    let includesAudio: Bool
    let verifiedFileCount: Int
    let audioBytes: UInt64
    let meetings: [Meeting]
}

/// Leitor restrito ao formato emitido pelo PortableZipWriter. Não extrai
/// arquivos, não executa conteúdo e não toca na biblioteca ou no CloudKit.
nonisolated enum LibraryBackupInspector {
    static let maximumEntries = 100_000
    static let maximumJSONBytes = 16 * 1_024 * 1_024
    static let maximumArchiveBytes: UInt64 = 256 * 1_024 * 1_024 * 1_024

    static func inspect(_ url: URL, progress: @Sendable (Int, Int) -> Void = { _, _ in }) throws -> LibraryBackupInspection {
        let reader = try Reader(url)
        defer { reader.close() }
        return try inspect(reader, progress: progress)
    }

    private static func inspect(_ reader: Reader, progress: @Sendable (Int, Int) -> Void) throws -> LibraryBackupInspection {
        let entries = try reader.entries()
        guard let metadata = entries.first(where: { $0.name == "metadata.json" }) else { throw LibraryBackupInspectionError.unsupported }
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let index: LibraryBackupIndex
        do { index = try decoder.decode(LibraryBackupIndex.self, from: reader.data(metadata)) }
        catch is CancellationError { throw CancellationError() }
        catch { throw LibraryBackupInspectionError.damaged }
        guard (1...2).contains(index.schemaVersion), index.format == "prometheus-portable-library" else { throw LibraryBackupInspectionError.unsupported }
        guard !index.meetings.isEmpty, index.meetings.count <= 10_000,
              index.createdAt.timeIntervalSince1970.isFinite,
              index.sourceDevice.utf8.count <= 256,
              Set(index.meetings.map(\.recordingID)).count == index.meetings.count,
              index.files.count == entries.count - 1 else { throw LibraryBackupInspectionError.damaged }
        var receipts: [String: PortableZipWriter.Receipt] = [:]
        for file in index.files {
            guard PortableZipWriter.validPath(file.path), file.path != "metadata.json",
                  file.sha256.count == 64, file.sha256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
                  receipts.updateValue(file, forKey: file.path) == nil else { throw LibraryBackupInspectionError.damaged }
        }
        let byName = Dictionary(uniqueKeysWithValues: entries.map { ($0.name, $0) })
        var allowed = Set(["metadata.json"]), meetings: [LibraryBackupInspection.Meeting] = []
        let grouped = Dictionary(grouping: entries.filter { $0.name != "metadata.json" }) { $0.name.split(separator: "/").prefix(2).joined(separator: "/") + "/" }
        var documentBytes: UInt64 = 0
        var audioBytes: UInt64 = 0
        for item in index.meetings {
            try Task.checkCancellation()
            let prefix = "recordings/\(item.recordingID.uuidString.lowercased())/"
            guard item.documentPath == prefix + "meeting.json", item.audioIncluded == index.includesAudio,
                  let entry = byName[item.documentPath] else { throw LibraryBackupInspectionError.damaged }
            documentBytes += entry.size
            guard documentBytes <= 64 * 1_024 * 1_024 else { throw LibraryBackupInspectionError.limit }
            let document: LibraryBackupDocument
            do { document = try decoder.decode(LibraryBackupDocument.self, from: reader.data(entry)) }
            catch is CancellationError { throw CancellationError() }
            catch { throw LibraryBackupInspectionError.damaged }
            guard document.isValid, document.recordingID == item.recordingID else { throw LibraryBackupInspectionError.damaged }
            let names = [item.documentPath, prefix + "transcripts.txt", prefix + "notes.txt"]
            guard names.allSatisfy({ byName[$0] != nil }) else { throw LibraryBackupInspectionError.damaged }
            allowed.formUnion(names)
            var foundAudio = false
            for file in grouped[prefix] ?? [] where !names.contains(file.name) {
                let relative = String(file.name.dropFirst(prefix.count))
                // Artifacts are opaque here, never interpreted as executable paths.
                let original = relative.hasPrefix("originals/")
                guard item.audioIncluded,
                      original ? (index.schemaVersion == 2 && LibraryBackupOriginals.valid(relative))
                        : (relative == "audio.m4a" || relative.hasSuffix(".m4a") || relative.hasSuffix(".caf") || relative.hasSuffix(".json")) else {
                    throw LibraryBackupInspectionError.damaged
                }
                allowed.insert(file.name)
                if original { guard file.size > 0 else { throw LibraryBackupInspectionError.damaged } }
                if !original && (relative.hasSuffix(".m4a") || relative.hasSuffix(".caf")) {
                    guard file.size > 0 else { throw LibraryBackupInspectionError.damaged }
                    foundAudio = true; audioBytes += file.size
                }
            }
            guard foundAudio == item.audioIncluded else { throw LibraryBackupInspectionError.damaged }
            meetings.append(.init(id: document.recordingID, title: document.title, createdAt: document.createdAt,
                duration: document.duration, includesAudio: item.audioIncluded,
                transcriptCount: document.transcripts.count + document.macVersions.count,
                resultCount: document.results.count + document.analyses.count))
        }
        guard allowed == Set(byName.keys), Set(receipts.keys) == Set(byName.keys).subtracting(["metadata.json"]) else {
            throw LibraryBackupInspectionError.damaged
        }
        for (offset, entry) in entries.enumerated() {
            let digest = try reader.digest(entry)
            if entry.name != "metadata.json" {
                guard let expected = receipts[entry.name], expected.byteCount == entry.size,
                      expected.sha256 == digest else { throw LibraryBackupInspectionError.damaged }
            }
            progress(offset + 1, entries.count)
        }
        try reader.validateUnchanged()
        return .init(createdAt: index.createdAt, sourceDevice: index.sourceDevice, includesAudio: index.includesAudio,
            verifiedFileCount: entries.count, audioBytes: audioBytes, meetings: meetings)
    }

    /// Revalida o arquivo escolhido e extrai somente para uma pasta privada
    /// nova. A biblioteca não é um destino permitido desta operação.
    static func stage(_ url: URL, beneath root: URL, maximumMeetings: Int = 10_000, requireAudio: Bool = false,
                      progress: @Sendable (Int, Int) -> Void = { _, _ in }) throws -> LibraryBackupStage {
        let reader = try Reader(url); defer { reader.close() }
        let inspection = try inspect(reader, progress: progress)
        guard inspection.meetings.count <= maximumMeetings else { throw LibraryBackupInspectionError.limit }
        guard !requireAudio || inspection.includesAudio else { throw LibraryBackupInspectionError.audioMissing }
        let entries = try reader.entries()
        let manager = FileManager.default
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        guard try root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else { throw LibraryBackupInspectionError.damaged }
        let folder = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        guard mkdir(folder.path, S_IRWXU) == 0 else { throw POSIXError(.EEXIST) }
        var success = false
        defer { if !success { try? manager.removeItem(at: folder) } }
        var excluded = URLResourceValues(); excluded.isExcludedFromBackup = true
        var protectedFolder = folder; try protectedFolder.setResourceValues(excluded)
        #if os(iOS)
        try manager.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: folder.path)
        #endif
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let indexEntry = try entries.first(where: { $0.name == "metadata.json" }).unwrapBackup()
        let index = try decoder.decode(LibraryBackupIndex.self, from: reader.data(indexEntry))
        var receipts: [String: PortableZipWriter.Receipt] = [:]
        for item in index.files {
            guard receipts.updateValue(item, forKey: item.path) == nil else { throw LibraryBackupInspectionError.damaged }
        }
        for entry in entries {
            try Task.checkCancellation()
            let output = folder.appendingPathComponent(entry.name)
            try manager.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
            let descriptor = Darwin.open(output.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, S_IRUSR | S_IWUSR)
            guard descriptor >= 0 else { throw LibraryBackupInspectionError.damaged }
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            defer { try? handle.close() }
            let hash = try reader.digest(entry) { try handle.write(contentsOf: $0) }
            if entry.name != "metadata.json" {
                guard receipts[entry.name]?.sha256 == hash, receipts[entry.name]?.byteCount == entry.size else { throw LibraryBackupInspectionError.damaged }
            }
            try handle.synchronize(); try handle.close()
            #if os(iOS)
            try manager.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: output.path)
            #endif
        }
        try reader.validateUnchanged()
        let documents = try inspection.meetings.map {
            try decoder.decode(LibraryBackupDocument.self, from: Data(contentsOf: folder.appendingPathComponent("recordings/\($0.id.uuidString.lowercased())/meeting.json")))
        }
        success = true
        return .init(directory: folder, inspection: inspection, documents: documents, files: index.files)
    }

    private struct Entry { let name: String; let size: UInt64; let crc: UInt32; let offset: UInt64; let content: UInt64 }
    private final class Reader {
        let url: URL, handle: FileHandle, descriptor: Int32, size: UInt64
        let opened: stat
        init(_ url: URL) throws {
            self.url = url
            let descriptor = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
            guard descriptor >= 0 else { throw LibraryBackupInspectionError.unsupported }
            var info = stat()
            guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size >= 98 else {
                Darwin.close(descriptor); throw LibraryBackupInspectionError.unsupported
            }
            guard UInt64(info.st_size) <= maximumArchiveBytes else { Darwin.close(descriptor); throw LibraryBackupInspectionError.limit }
            self.descriptor = descriptor; opened = info; size = UInt64(info.st_size)
            handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        }
        func close() { try? handle.close() }
        func read(_ at: UInt64, _ count: Int) throws -> Data {
            try Task.checkCancellation()
            guard count >= 0, at <= size, UInt64(count) <= size - at else { throw LibraryBackupInspectionError.damaged }
            try handle.seek(toOffset: at)
            guard let data = try handle.read(upToCount: count), data.count == count else { throw LibraryBackupInspectionError.damaged }
            return data
        }
        func entries() throws -> [Entry] {
            // No comment, multidisk, compression or encryption in format 1.
            let tail = try read(size - 98, 98)
            guard try tail.u32(0) == 0x06064b50, try tail.u64(4) == 44,
                  try tail.u32(16) == 0, try tail.u32(20) == 0, try tail.u64(24) == tail.u64(32),
                  try tail.u32(56) == 0x07064b50, try tail.u32(60) == 0, try tail.u64(64) == size - 98, try tail.u32(72) == 1,
                  try tail.u32(76) == 0x06054b50, try tail.u16(80) == 0, try tail.u16(82) == 0,
                  try tail.u16(84) == UInt16.max, try tail.u16(86) == UInt16.max,
                  try tail.u32(88) == UInt32.max, try tail.u32(92) == UInt32.max, try tail.u16(96) == 0 else { throw LibraryBackupInspectionError.unsupported }
            let count = try tail.u64(32), centralSize = try tail.u64(40), start = try tail.u64(48)
            guard count > 0, count <= UInt64(maximumEntries), centralSize <= 64 * 1_024 * 1_024 else { throw LibraryBackupInspectionError.limit }
            guard start <= size - 98, centralSize == size - 98 - start else { throw LibraryBackupInspectionError.damaged }
            var cursor = start, expectedLocal: UInt64 = 0, names = Set<String>(), result: [Entry] = []
            for _ in 0..<count {
                let header = try read(cursor, 46)
                guard try header.u32(0) == 0x02014b50, try header.u16(6) == 45, try header.u16(8) == 0x0808,
                      try header.u16(10) == 0, try header.u32(20) == UInt32.max, try header.u32(24) == UInt32.max,
                      try header.u16(30) == 28, try header.u16(32) == 0, try header.u16(34) == 0,
                      try header.u16(36) == 0, try header.u32(38) == 0, try header.u32(42) == UInt32.max else { throw LibraryBackupInspectionError.unsupported }
                let length = Int(try header.u16(28))
                guard length > 0, cursor <= size - 98, UInt64(46 + length + 28) <= size - 98 - cursor else { throw LibraryBackupInspectionError.damaged }
                let nameBytes = try read(cursor + 46, length), extra = try read(cursor + 46 + UInt64(length), 28)
                guard let name = String(data: nameBytes, encoding: .utf8), PortableZipWriter.validPath(name),
                      names.insert(name.lowercased()).inserted, try extra.u16(0) == 1, try extra.u16(2) == 24,
                      try extra.u64(4) == extra.u64(12), try extra.u64(20) == expectedLocal else { throw LibraryBackupInspectionError.damaged }
                let fileSize = try extra.u64(4), offset = try extra.u64(20), crc = try header.u32(16)
                let local = try read(offset, 30)
                guard try local.u32(0) == 0x04034b50, try local.u16(4) == 45, try local.u16(6) == 0x0808,
                      try local.u16(8) == 0, try local.u32(14) == 0, try local.u32(18) == UInt32.max,
                      try local.u32(22) == UInt32.max, try local.u16(26) == length, try local.u16(28) == 20,
                      try read(offset + 30, length) == nameBytes else { throw LibraryBackupInspectionError.damaged }
                let localExtra = try read(offset + 30 + UInt64(length), 20)
                guard try localExtra.u16(0) == 1, try localExtra.u16(2) == 16, try localExtra.u64(4) == 0, try localExtra.u64(12) == 0 else { throw LibraryBackupInspectionError.damaged }
                let content = offset + 50 + UInt64(length)
                guard content <= start, start - content >= 24, fileSize <= start - content - 24 else { throw LibraryBackupInspectionError.damaged }
                let descriptor = try read(content + fileSize, 24)
                guard try descriptor.u32(0) == 0x08074b50, try descriptor.u32(4) == crc,
                      try descriptor.u64(8) == fileSize, try descriptor.u64(16) == fileSize else { throw LibraryBackupInspectionError.damaged }
                expectedLocal = content + fileSize + 24
                result.append(.init(name: name, size: fileSize, crc: crc, offset: offset, content: content))
                cursor += UInt64(46 + length + 28)
            }
            guard cursor == start + centralSize, expectedLocal == start else { throw LibraryBackupInspectionError.damaged }
            return result
        }
        func data(_ entry: Entry) throws -> Data {
            guard entry.size <= UInt64(maximumJSONBytes) else { throw LibraryBackupInspectionError.limit }
            return try read(entry.content, Int(entry.size))
        }
        func digest(_ entry: Entry, consuming: (Data) throws -> Void = { _ in }) throws -> String {
            var hash = SHA256(), crc: UInt32 = .max, cursor: UInt64 = 0
            while cursor < entry.size {
                let bytes = try read(entry.content + cursor, Int(min(entry.size - cursor, UInt64(PortableZipWriter.bufferSize))))
                try consuming(bytes)
                hash.update(data: bytes)
                for byte in bytes { crc = LibraryBackupInspector.crcTable[Int((crc ^ UInt32(byte)) & 255)] ^ (crc >> 8) }
                cursor += UInt64(bytes.count)
            }
            guard crc ^ .max == entry.crc else { throw LibraryBackupInspectionError.damaged }
            return hash.finalize().map { String(format: "%02x", $0) }.joined()
        }
        func validateUnchanged() throws {
            try Task.checkCancellation()
            var final = stat(), path = stat()
            guard fstat(descriptor, &final) == 0, lstat(url.path, &path) == 0,
                  path.st_mode & S_IFMT == S_IFREG, path.st_dev == opened.st_dev, path.st_ino == opened.st_ino,
                  final.st_size == opened.st_size, path.st_size == opened.st_size,
                  final.st_mtimespec.tv_sec == opened.st_mtimespec.tv_sec, final.st_mtimespec.tv_nsec == opened.st_mtimespec.tv_nsec,
                  final.st_ctimespec.tv_sec == opened.st_ctimespec.tv_sec, final.st_ctimespec.tv_nsec == opened.st_ctimespec.tv_nsec else {
                throw LibraryBackupInspectionError.changed
            }
        }
    }
    private static let crcTable: [UInt32] = (0..<256).map { value in
        var crc = UInt32(value)
        for _ in 0..<8 { crc = crc & 1 == 1 ? (crc >> 1) ^ 0xedb88320 : crc >> 1 }
        return crc
    }
}

nonisolated struct LibraryBackupStage: Sendable {
    let directory: URL
    let inspection: LibraryBackupInspection
    let documents: [LibraryBackupDocument]
    let files: [PortableZipWriter.Receipt]

    static func cleanupExpired(beneath root: URL, now: Date = .now) {
        guard root.lastPathComponent == "LibraryRestoreStaging",
              (try? root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
              let directories = try? FileManager.default.contentsOfDirectory(at: root,
                includingPropertiesForKeys: [.isSymbolicLinkKey, .isDirectoryKey, .contentModificationDateKey]) else { return }
        for folder in directories {
            guard UUID(uuidString: folder.lastPathComponent) != nil,
                  let values = try? folder.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey, .contentModificationDateKey]),
                  values.isSymbolicLink == false, values.isDirectory == true,
                  let modified = values.contentModificationDate, now.timeIntervalSince(modified) >= 86_400 else { continue }
            try? FileManager.default.removeItem(at: folder)
        }
    }

    func discard(beneath root: URL) throws {
        // URL equality distingue a dica de diretório (barra final). A fronteira
        // é o caminho normalizado do pai, não essa dica de apresentação.
        guard directory.deletingLastPathComponent().standardizedFileURL.path == root.standardizedFileURL.path,
              UUID(uuidString: directory.lastPathComponent) != nil,
              try root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false,
              try directory.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else { throw LibraryBackupInspectionError.damaged }
        try FileManager.default.removeItem(at: directory)
    }
}

private extension Optional {
    nonisolated func unwrapBackup() throws -> Wrapped {
        guard let self else { throw LibraryBackupInspectionError.damaged }; return self
    }
}

private extension Data {
    nonisolated func u16(_ at: Int) throws -> UInt16 { try number(at, bytes: 2) }
    nonisolated func u32(_ at: Int) throws -> UInt32 { try number(at, bytes: 4) }
    nonisolated func u64(_ at: Int) throws -> UInt64 { try number(at, bytes: 8) }
    nonisolated func number<T: FixedWidthInteger>(_ at: Int, bytes: Int) throws -> T {
        guard at >= 0, at <= count, bytes <= count - at else { throw LibraryBackupInspectionError.damaged }
        var value: T = 0
        for i in 0..<bytes { value |= T(self[startIndex + at + i]) << (i * 8) }
        return value
    }
}
