import Foundation
import CryptoKit
import Darwin

/// ZIP64 sem compressão: AAC já é comprimido. Lê no máximo 1 MiB de áudio
/// por vez, inclusive para arquivos/arquivos ZIP maiores que 4 GiB.
/// Não recebe nomes de caminhos da pessoa nem executa ferramentas externas.
nonisolated final class PortableZipWriter {
    struct Receipt: Codable, Sendable, Equatable {
        let path: String
        let byteCount: UInt64
        let sha256: String
    }
    private struct Central {
        let name: Data
        let crc: UInt32
        let size: UInt64
        let offset: UInt64
    }
    private let handle: FileHandle
    private var position: UInt64 = 0
    private var records: [Central] = []
    private var names = Set<String>()
    private var finished = false
    static let bufferSize = 1_024 * 1_024

    init(url: URL) throws {
        let descriptor = Darwin.open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }
    deinit { try? handle.close() }

    func add(data: Data, path: String) throws -> Receipt {
        var offset = 0
        return try add(path: path) {
            guard offset < data.count else { return Data() }
            let end = min(data.count, offset + Self.bufferSize)
            defer { offset = end }
            return data.subdata(in: offset..<end)
        }
    }

    func add(file: URL, path: String, allowedRoot: URL,
             expectedSHA256: String? = nil, expectedByteCount: Int64? = nil, allowEmpty: Bool = false,
             onBytes: (UInt64) -> Void = { _ in }) throws -> Receipt {
        let source = file.standardizedFileURL
        let root = allowedRoot.resolvingSymlinksInPath().standardizedFileURL
        guard source.resolvingSymlinksInPath().path.hasPrefix(root.path + "/") else { throw LibraryBackupError.unsafeFile }
        // Rejeita links em qualquer componente abaixo da raiz aprovada.
        var cursor = source
        while cursor.resolvingSymlinksInPath() != root {
            guard cursor.path != "/", try cursor.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
                throw LibraryBackupError.unsafeFile
            }
            cursor.deleteLastPathComponent()
        }
        let before = try source.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey, .fileResourceIdentifierKey])
        guard before.isRegularFile == true, let expectedSize = before.fileSize,
              expectedSize > 0 || allowEmpty && expectedSize == 0 else { throw LibraryBackupError.audioUnavailable }
        let descriptor = Darwin.open(source.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { throw LibraryBackupError.unsafeFile }
        let input = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? input.close() }
        var opened = stat()
        guard fstat(descriptor, &opened) == 0, opened.st_mode & S_IFMT == S_IFREG,
              opened.st_size == Int64(expectedSize) else { throw LibraryBackupError.unsafeFile }
        let receipt = try add(path: path) {
            let data = try input.read(upToCount: Self.bufferSize) ?? Data()
            onBytes(UInt64(data.count))
            return data
        }
        // URLResourceValues pode devolver metadados em cache. A verificação
        // final usa o descritor aberto e lstat fresco do caminho, não o cache.
        var sealed = stat(), currentPath = stat()
        guard fstat(descriptor, &sealed) == 0, lstat(source.path, &currentPath) == 0,
              receipt.byteCount == UInt64(expectedSize), sealed.st_size == opened.st_size,
              currentPath.st_mode & S_IFMT == S_IFREG,
              currentPath.st_dev == opened.st_dev, currentPath.st_ino == opened.st_ino,
              currentPath.st_size == opened.st_size,
              sealed.st_mtimespec.tv_sec == opened.st_mtimespec.tv_sec,
              sealed.st_mtimespec.tv_nsec == opened.st_mtimespec.tv_nsec,
              sealed.st_ctimespec.tv_sec == opened.st_ctimespec.tv_sec,
              sealed.st_ctimespec.tv_nsec == opened.st_ctimespec.tv_nsec else {
            throw LibraryBackupError.sourceChanged
        }
        if let expectedSHA256, !expectedSHA256.isEmpty,
           receipt.sha256 != expectedSHA256.lowercased() { throw LibraryBackupError.integrity }
        if let expectedByteCount, expectedByteCount != Int64(exactly: receipt.byteCount) { throw LibraryBackupError.integrity }
        return receipt
    }

    private func add(path: String, next: () throws -> Data) throws -> Receipt {
        try Task.checkCancellation()
        guard !finished, Self.validPath(path), names.insert(path.lowercased()).inserted,
              let name = path.data(using: .utf8), name.count <= Int(UInt16.max) else { throw LibraryBackupError.unsafeFile }
        let start = position
        // bit 3=data descriptor, bit 11=UTF-8. Tamanhos reais no descriptor.
        var header = Data()
        header.le(UInt32(0x04034b50)); header.le(UInt16(45)); header.le(UInt16(0x0808)); header.le(UInt16(0))
        header.le(UInt16(0)); header.le(UInt16(33)); header.le(UInt32(0))
        header.le(UInt32.max); header.le(UInt32.max); header.le(UInt16(name.count)); header.le(UInt16(20))
        header.append(name); header.le(UInt16(1)); header.le(UInt16(16)); header.le(UInt64(0)); header.le(UInt64(0))
        try write(header)
        var crc: UInt32 = .max, size: UInt64 = 0, hash = SHA256()
        while true {
            try Task.checkCancellation()
            let data = try next()
            guard !data.isEmpty else { break }
            guard size <= UInt64.max - UInt64(data.count) else { throw LibraryBackupError.tooLarge }
            size += UInt64(data.count)
            for byte in data { crc = Self.crcTable[Int((crc ^ UInt32(byte)) & 255)] ^ (crc >> 8) }
            hash.update(data: data)
            try write(data)
        }
        crc ^= .max
        var descriptor = Data()
        descriptor.le(UInt32(0x08074b50)); descriptor.le(crc); descriptor.le(size); descriptor.le(size)
        try write(descriptor)
        records.append(.init(name: name, crc: crc, size: size, offset: start))
        return .init(path: path, byteCount: size, sha256: hash.finalize().map { String(format: "%02x", $0) }.joined())
    }

    func finish() throws {
        guard !finished else { throw LibraryBackupError.invalid }
        try Task.checkCancellation()
        let centralStart = position
        for record in records {
            try Task.checkCancellation()
            var data = Data()
            data.le(UInt32(0x02014b50)); data.le(UInt16(45)); data.le(UInt16(45)); data.le(UInt16(0x0808)); data.le(UInt16(0))
            data.le(UInt16(0)); data.le(UInt16(33)); data.le(record.crc); data.le(UInt32.max); data.le(UInt32.max)
            data.le(UInt16(record.name.count)); data.le(UInt16(28)); data.le(UInt16(0)); data.le(UInt16(0)); data.le(UInt16(0))
            data.le(UInt32(0)); data.le(UInt32.max); data.append(record.name)
            data.le(UInt16(1)); data.le(UInt16(24)); data.le(record.size); data.le(record.size); data.le(record.offset)
            try write(data)
        }
        let centralSize = position - centralStart, zip64Offset = position
        var end = Data()
        end.le(UInt32(0x06064b50)); end.le(UInt64(44)); end.le(UInt16(45)); end.le(UInt16(45))
        end.le(UInt32(0)); end.le(UInt32(0)); end.le(UInt64(records.count)); end.le(UInt64(records.count))
        end.le(centralSize); end.le(centralStart)
        end.le(UInt32(0x07064b50)); end.le(UInt32(0)); end.le(zip64Offset); end.le(UInt32(1))
        end.le(UInt32(0x06054b50)); end.le(UInt16(0)); end.le(UInt16(0)); end.le(UInt16.max); end.le(UInt16.max)
        end.le(UInt32.max); end.le(UInt32.max); end.le(UInt16(0))
        try write(end)
        try handle.synchronize()
        try handle.close()
        finished = true
    }

    private func write(_ data: Data) throws {
        guard position <= UInt64.max - UInt64(data.count) else { throw LibraryBackupError.tooLarge }
        try handle.write(contentsOf: data)
        position += UInt64(data.count)
    }
    static func validPath(_ path: String) -> Bool {
        !path.isEmpty && !path.hasPrefix("/") && !path.contains("\\") && !path.contains(":")
            && !path.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 })
            && path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }
    private static let crcTable: [UInt32] = (0..<256).map { value in
        var crc = UInt32(value)
        for _ in 0..<8 { crc = crc & 1 == 1 ? (crc >> 1) ^ 0xedb88320 : crc >> 1 }
        return crc
    }
}

private extension Data {
    nonisolated mutating func le<T: FixedWidthInteger>(_ value: T) {
        var encoded = value.littleEndian
        Swift.withUnsafeBytes(of: &encoded) { append(contentsOf: $0) }
    }
}
