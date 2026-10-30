import Foundation
import Testing
@testable import Prometheus

struct LibraryBackupInspectionTests {
    private func root() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("inspection-test-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }
    private func document(_ id: UUID = UUID()) -> LibraryBackupDocument {
        .init(recordingID: id, title: "Reunião sintética", createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            startedAt: nil, endedAt: nil, duration: 15, timeZoneIdentifier: "America/Sao_Paulo", notes: "Notas sintéticas únicas",
            transcripts: [], speakers: [], analyses: [], results: [], selectedTranscriptID: nil)
    }
    private func archive(_ root: URL, audio: Bool = false) throws -> URL {
        let source = root.appendingPathComponent("source.m4a")
        try Data(repeating: 42, count: 100).write(to: source)
        return try LibraryBackupBuilder.build([.init(document: document(), audio: [.init(relativeName: "audio.m4a", source: source, allowedRoot: root)])],
            includeAudio: audio, sourceDevice: "Fixture", root: root.appendingPathComponent("exports"))
    }
    private func crafted(_ root: URL, version: Int = 1, badHash: Bool = false, extra: Bool = false,
                         duplicateMeeting: Bool = false, wrongPath: Bool = false) throws -> URL {
        let doc = document(), prefix = "recordings/\(doc.recordingID.uuidString.lowercased())/"
        let url = root.appendingPathComponent("crafted.zip"), writer = try PortableZipWriter(url: url)
        let encoder = LibraryBackupBuilder.encoder()
        var receipts = [try writer.add(data: encoder.encode(doc), path: prefix + "meeting.json"),
            try writer.add(data: Data(), path: prefix + "transcripts.txt"), try writer.add(data: Data(), path: prefix + "notes.txt")]
        if extra { receipts.append(try writer.add(data: Data([1]), path: "unlisted.bin")) }
        if badHash { receipts[0] = .init(path: receipts[0].path, byteCount: receipts[0].byteCount, sha256: String(repeating: "0", count: 64)) }
        let meeting = LibraryBackupIndex.Meeting(recordingID: doc.recordingID,
            documentPath: wrongPath ? "../meeting.json" : prefix + "meeting.json", audioIncluded: false)
        let index = LibraryBackupIndex(schemaVersion: version, format: "prometheus-portable-library", createdAt: .now,
            sourceDevice: "Fixture", includesAudio: false, meetings: duplicateMeeting ? [meeting, meeting] : [meeting], files: receipts, scope: "Fixture")
        _ = try writer.add(data: encoder.encode(index), path: "metadata.json"); try writer.finish()
        return url
    }

    @Test(arguments: [false, true]) func roundTripIsReadOnlyAndDistinguishesAudio(audio: Bool) throws {
        let root = try root(); defer { try? FileManager.default.removeItem(at: root) }
        let url = try archive(root, audio: audio), before = try Data(contentsOf: url)
        let result = try LibraryBackupInspector.inspect(url)
        #expect(result.meetings.count == 1 && result.meetings[0].title == "Reunião sintética")
        #expect(result.includesAudio == audio && result.meetings[0].includesAudio == audio)
        #expect(result.audioBytes == (audio ? 100 : 0))
        #expect(result.verifiedFileCount == (audio ? 5 : 4))
        #expect(try Data(contentsOf: url) == before)
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: root.path)) == ["source.m4a", "exports"])
    }
    @Test(arguments: [false, true]) func discardAcceptsEquivalentDirectoryURLHints(directoryHint: Bool) throws {
        let root = try root(); defer { try? FileManager.default.removeItem(at: root) }
        let url = try archive(root)
        let staging = root.appendingPathComponent("LibraryRestoreStaging", isDirectory: directoryHint)
        let prepared = try LibraryBackupInspector.stage(url, beneath: staging)
        let before = try Data(contentsOf: url)
        try prepared.discard(beneath: staging)
        #expect(!FileManager.default.fileExists(atPath: prepared.directory.path))
        #expect(try Data(contentsOf: url) == before)
    }
    @Test(arguments: [0, 1, 22, 56, 97, 98, 200]) func truncatedFilesAreRejected(removed: Int) throws {
        let root = try root(); defer { try? FileManager.default.removeItem(at: root) }
        let url = try archive(root)
        var bytes = try Data(contentsOf: url)
        if removed == 0 { bytes = Data() } else { bytes.removeLast(min(removed, bytes.count)) }
        try bytes.write(to: url)
        #expect(throws: (any Error).self) { try LibraryBackupInspector.inspect(url) }
    }
    @Test func corruptPayloadCannotPassCRCAndDigest() throws {
        let root = try root(); defer { try? FileManager.default.removeItem(at: root) }
        let url = try archive(root), pattern = Data("Notas sintéticas únicas".utf8)
        var bytes = try Data(contentsOf: url)
        let range = try #require(bytes.range(of: pattern)); bytes[range.lowerBound] ^= 1
        try bytes.write(to: url)
        #expect(throws: (any Error).self) { try LibraryBackupInspector.inspect(url) }
    }
    @Test(arguments: ["version", "hash", "extra", "duplicate", "path"])
    func invalidManifestCannotBeAccepted(kind: String) throws {
        let root = try root(); defer { try? FileManager.default.removeItem(at: root) }
        let url = try crafted(root, version: kind == "version" ? 2 : 1, badHash: kind == "hash", extra: kind == "extra",
            duplicateMeeting: kind == "duplicate", wrongPath: kind == "path")
        #expect(throws: (any Error).self) { try LibraryBackupInspector.inspect(url) }
    }
    @Test func symlinkIsNotFollowed() throws {
        let root = try root(); defer { try? FileManager.default.removeItem(at: root) }
        let url = try archive(root), link = root.appendingPathComponent("link.zip")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
        #expect(throws: (any Error).self) { try LibraryBackupInspector.inspect(link) }
    }
    @Test(arguments: ["compression", "encrypted", "attributes", "count", "offset", "size", "trailer"])
    func unsafeContainerMetadataIsRejected(kind: String) throws {
        let root = try root(); defer { try? FileManager.default.removeItem(at: root) }
        let url = try archive(root)
        var bytes = try Data(contentsOf: url)
        let central = try #require(bytes.range(of: Data([0x50, 0x4b, 1, 2]))).lowerBound
        switch kind {
        case "compression": bytes[central + 10] = 8
        case "encrypted": bytes[central + 8] |= 1
        case "attributes": bytes[central + 38] = 1
        case "count": for index in 0..<8 { bytes[bytes.count - 98 + 32 + index] = 255 }
        case "offset": bytes[central + 42] = 0
        case "size":
            let length = Int(bytes[central + 28]) | (Int(bytes[central + 29]) << 8)
            for index in 0..<8 { bytes[central + 46 + length + 4 + index] = 255 }
        default: bytes.append(0)
        }
        try bytes.write(to: url)
        #expect(throws: (any Error).self) { try LibraryBackupInspector.inspect(url) }
    }
    @Test func changeDuringVerificationIsNotPublished() throws {
        let root = try root(); defer { try? FileManager.default.removeItem(at: root) }
        let url = try archive(root)
        #expect(throws: LibraryBackupInspectionError.self) {
            try LibraryBackupInspector.inspect(url) { complete, _ in
                if complete == 1 { try? FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: url.path) }
            }
        }
    }
    @Test func cancellationStopsBeforeReturningPreview() async throws {
        let root = try root(); defer { try? FileManager.default.removeItem(at: root) }
        let url = try archive(root)
        let worker = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return try LibraryBackupInspector.inspect(url)
        }
        do { _ = try await worker.value; Issue.record("Cancelamento ignorado") } catch is CancellationError {} catch { Issue.record("Erro inesperado: \(error)") }
    }
    @MainActor @Test func activeCaptureAndCancellationNeverPublishResult() async throws {
        let root = try root(); defer { try? FileManager.default.removeItem(at: root) }
        let url = try archive(root), controller = LibraryBackupInspectionController()
        controller.start(url, captureIsActive: { true })
        #expect(!controller.isChecking && controller.result == nil && controller.message != nil)
        controller.start(url, captureIsActive: { false }); controller.cancel()
        let deadline = ContinuousClock.now + .seconds(5)
        while controller.isChecking && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!controller.isChecking && controller.result == nil)
        controller.start(url, captureIsActive: { false })
        while controller.isChecking && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!controller.isChecking && controller.result?.meetings.count == 1)
    }
}
