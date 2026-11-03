import Foundation
import CryptoKit

@main struct LibraryBackupChecks {
    static func main() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent("prometheus-zip-check-\(UUID())")
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: root) }
        let source = root.appendingPathComponent("audio.m4a")
        let original = Data(repeating: 0x61, count: PortableZipWriter.bufferSize * 2 + 31)
        try original.write(to: source)
        let document = LibraryBackupDocument(recordingID: UUID(), title: "Reunião sintética / sem path no ZIP",
            createdAt: Date(timeIntervalSince1970: 1_700_000_000), startedAt: nil, endedAt: nil, duration: 20,
            timeZoneIdentifier: "America/Sao_Paulo", notes: "Notas de teste", transcripts: [
                .init(id: UUID(), languageIdentifier: "pt-BR", engine: "Fixture", engineVersion: "1", text: "Conteúdo íntegro.", segments: [])
            ], speakers: [], analyses: [], results: [], selectedTranscriptID: nil)
        let sha = SHA256.hash(data: original).map { String(format: "%02x", $0) }.joined()
        let input = LibraryBackupInput(document: document, audio: [.init(relativeName: "audio.m4a", source: source, allowedRoot: root, checksum: sha)])
        let archive = try LibraryBackupBuilder.build([input], includeAudio: true, sourceDevice: "Synthetic Mac", root: root.appendingPathComponent("exports"))
        let inspected = try LibraryBackupInspector.inspect(archive)
        precondition(inspected.meetings.count == 1 && inspected.includesAudio && inspected.verifiedFileCount == 5)
        precondition(inspected.audioBytes == UInt64(original.count))
        let tested = try process(["-t", archive.path])
        precondition(tested.contains("No errors detected"), tested)
        let indexData = try rawProcess(["-p", archive.path, "metadata.json"])
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let index = try decoder.decode(LibraryBackupIndex.self, from: indexData)
        precondition(index.includesAudio && index.meetings.count == 1 && index.files.count == 4)
        precondition(!String(decoding: indexData, as: UTF8.self).contains(root.path))
        let audioPath = try required(index.files.first(where: { $0.path.hasSuffix("audio.m4a") }))
        precondition(audioPath.sha256 == sha && audioPath.byteCount == UInt64(original.count))
        let copiedAudio = try rawProcess(["-p", archive.path, audioPath.path])
        precondition(copiedAudio == original)
        for receipt in index.files {
            let data = try rawProcess(["-p", archive.path, receipt.path])
            precondition(UInt64(data.count) == receipt.byteCount)
            precondition(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == receipt.sha256)
        }
        let unchanged = try Data(contentsOf: source)
        precondition(unchanged == original)
        let textOnly = try LibraryBackupBuilder.build([.init(document: document, audio: [])], includeAudio: false,
            sourceDevice: "Synthetic Mac", root: root.appendingPathComponent("exports"))
        _ = try process(["-t", textOnly.path])
        let textIndex = try decoder.decode(LibraryBackupIndex.self, from: rawProcess(["-p", textOnly.path, "metadata.json"]))
        precondition(!textIndex.includesAudio && !textIndex.meetings[0].audioIncluded)
        let inspectedText = try LibraryBackupInspector.inspect(textOnly)
        precondition(!inspectedText.includesAudio && inspectedText.audioBytes == 0)
        let existing = root.appendingPathComponent("existing.zip")
        try Data([7, 8, 9]).write(to: existing)
        do { _ = try PortableZipWriter(url: existing); preconditionFailure("Sobrescreveu arquivo existente") } catch { }
        let unchangedExisting = try Data(contentsOf: existing)
        precondition(unchangedExisting == Data([7, 8, 9]))
        let online = root.appendingPathComponent("online-sources.mov")
        let onlineBytes = Data([1, 4, 7, 9])
        try onlineBytes.write(to: online)
        let originals = try LibraryBackupOriginals.collected(in: root, allowedRoot: root)
        precondition(originals.map(\.relativeName) == ["originals/online-sources.mov"])
        let extended = try LibraryBackupBuilder.build([.init(document: document, audio: input.audio + originals)],
            includeAudio: true, sourceDevice: "Synthetic Mac", root: root.appendingPathComponent("exports"))
        let extendedIndex = try decoder.decode(LibraryBackupIndex.self, from: rawProcess(["-p", extended.path, "metadata.json"]))
        precondition(extendedIndex.schemaVersion == 2)
        _ = try LibraryBackupInspector.inspect(extended)
        let originalPath = "recordings/\(document.recordingID.uuidString.lowercased())/originals/online-sources.mov"
        let extracted = try rawProcess(["-p", extended.path, originalPath])
        precondition(extracted == onlineBytes)
        let linkFolder = root.appendingPathComponent("originals")
        try manager.createDirectory(at: linkFolder, withIntermediateDirectories: false)
        try manager.createSymbolicLink(at: linkFolder.appendingPathComponent("online-sources.mov"), withDestinationURL: online)
        do { _ = try LibraryBackupOriginals.collected(in: linkFolder, allowedRoot: root, archived: true)
            preconditionFailure("Symlink accepted") } catch { }
        print("PASS: format 2 preserves opaque originals byte-for-byte and rejects linked sources.")
        print("PASS: ZIP64 lido pelo unzip do sistema; CRCs, SHA-256 de cada entrada, nomes portáteis, áudio byte a byte em blocos, textos sem áudio explicitamente marcados e arquivo existente preservado. Apenas fixtures sintéticas; sem biblioteca pessoal ou nuvem.")
    }
    private static func required<T>(_ value: T?) throws -> T { guard let value else { throw LibraryBackupError.invalid }; return value }
    private static func process(_ arguments: [String]) throws -> String { String(decoding: try rawProcess(arguments), as: UTF8.self) }
    private static func rawProcess(_ arguments: [String]) throws -> Data {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = arguments; process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw LibraryBackupError.integrity }
        return data
    }
}
