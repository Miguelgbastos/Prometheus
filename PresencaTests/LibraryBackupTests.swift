import Foundation
import CryptoKit
import Testing
import SwiftData
@testable import Prometheus

struct LibraryBackupTests {
    private func document(_ id: UUID = UUID()) -> LibraryBackupDocument {
        .init(recordingID: id, title: "Reunião / privada: ação", createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            startedAt: nil, endedAt: nil, duration: 10, timeZoneIdentifier: "America/Sao_Paulo",
            notes: "Anotação confidencial", transcripts: [.init(id: UUID(), languageIdentifier: "pt-BR", engine: "Fixture", engineVersion: "1",
                text: "Uma fala de teste.", segments: [])], speakers: [], analyses: [], results: [], selectedTranscriptID: nil)
    }
    private func root() throws -> URL {
        let value = FileManager.default.temporaryDirectory.appendingPathComponent("backup-test-\(UUID())")
        try FileManager.default.createDirectory(at: value, withIntermediateDirectories: true)
        return value
    }

    @Test func zip64ContainsPortableIndexAndCopiesOriginalBytesWithoutChangingThem() throws {
        let root = try root()
        defer { try? FileManager.default.removeItem(at: root) }
        let original = root.appendingPathComponent("original.m4a"), bytes = Data("123456789".utf8)
        try bytes.write(to: original)
        let before = try original.resourceValues(forKeys: [.contentModificationDateKey])
        let input = LibraryBackupInput(document: document(), audio: [.init(relativeName: "audio.m4a", source: original, allowedRoot: root)])
        let archive = try LibraryBackupBuilder.build([input], includeAudio: true, sourceDevice: "Fixture", root: root.appendingPathComponent("exports"))
        let data = try Data(contentsOf: archive)
        #expect(data.prefix(4) == Data([0x50, 0x4b, 3, 4]))
        #expect(data.range(of: Data([0x50, 0x4b, 6, 6])) != nil) // ZIP64 EOCD
        #expect(data.range(of: Data([0x50, 0x4b, 6, 7])) != nil) // locator
        #expect(data.range(of: Data([0x26, 0x39, 0xf4, 0xcb])) != nil) // CRC32 padrão de 123456789
        #expect(data.range(of: Data("metadata.json".utf8)) != nil)
        #expect(data.range(of: bytes) != nil)
        #expect(data.range(of: Data(root.path.utf8)) == nil)
        #expect(try Data(contentsOf: original) == bytes)
        #expect(try original.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate == before.contentModificationDate)
    }

    @Test func missingAudioFailsWithoutPublishingPartialAndTextOnlyIsExplicit() throws {
        let root = try root()
        defer { try? FileManager.default.removeItem(at: root) }
        let exports = root.appendingPathComponent("exports"), input = LibraryBackupInput(document: document(), audio: [])
        #expect(throws: LibraryBackupError.self) {
            try LibraryBackupBuilder.build([input], includeAudio: true, sourceDevice: "Fixture", root: exports)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: exports.path).isEmpty)
        let result = try LibraryBackupBuilder.build([input], includeAudio: false, sourceDevice: "Fixture", root: exports)
        #expect(result.lastPathComponent == "Prometheus-textos.zip")
        let content = String(decoding: try Data(contentsOf: result), as: UTF8.self)
        #expect(content.contains("\"audioIncluded\" : false"))
        #expect(content.contains("\"includesAudio\" : false"))
    }

    @Test func unsafePathsDuplicateNamesSymlinksAndWrongDigestAreRejected() throws {
        let root = try root()
        defer { try? FileManager.default.removeItem(at: root) }
        for path in ["../secret", "/etc/file", "a//b", "a/./b", "a\\b", "a:b", "a\u{0}b"] {
            #expect(!PortableZipWriter.validPath(path))
        }
        let file = root.appendingPathComponent("source"), link = root.appendingPathComponent("link")
        try Data([1, 2, 3]).write(to: file)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        let writer = try PortableZipWriter(url: root.appendingPathComponent("scratch.zip"))
        #expect(throws: LibraryBackupError.self) { try writer.add(file: link, path: "audio.m4a", allowedRoot: root) }
        _ = try writer.add(data: Data(), path: "empty.txt")
        #expect(throws: LibraryBackupError.self) { try writer.add(data: Data(), path: "EMPTY.txt") }
        #expect(throws: LibraryBackupError.self) { try writer.add(file: file, path: "changed.m4a", allowedRoot: root, expectedSHA256: String(repeating: "0", count: 64)) }
    }

    @Test func sourceMutationDuringCopyIsDetected() throws {
        let root = try root()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("source")
        try Data(repeating: 42, count: PortableZipWriter.bufferSize + 10).write(to: file)
        let writer = try PortableZipWriter(url: root.appendingPathComponent("scratch.zip"))
        var changed = false
        #expect(throws: LibraryBackupError.self) {
            try writer.add(file: file, path: "audio.m4a", allowedRoot: root, onBytes: { count in
                if count > 0 && !changed {
                    changed = true
                    try? FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: file.path)
                }
            })
        }
    }

    @Test func expiredCleanupIsRestrictedToOwnedDirectoriesAndNeverFollowsLinks() throws {
        let root = try root()
        defer { try? FileManager.default.removeItem(at: root) }
        let backups = root.appendingPathComponent(LibraryBackupBuilder.directoryName)
        let input = LibraryBackupInput(document: document(), audio: [])
        let archive = try LibraryBackupBuilder.build([input], includeAudio: false, sourceDevice: "Fixture", root: backups)
        #expect(LibraryBackupBuilder.storageUsage(root: backups) > 0)
        let unrelated = backups.appendingPathComponent("user-folder")
        try FileManager.default.createDirectory(at: unrelated, withIntermediateDirectories: false)
        let sentinel = unrelated.appendingPathComponent("preserve")
        try Data([1]).write(to: sentinel)
        let linked = backups.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: unrelated)
        LibraryBackupBuilder.cleanup(root: backups, now: Date().addingTimeInterval(86_500))
        #expect(!FileManager.default.fileExists(atPath: archive.path))
        #expect(FileManager.default.fileExists(atPath: sentinel.path))
        #expect(try linked.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true)
    }

    @Test func cancelledBuildLeavesNoArchiveAndNeverDeletesOriginal() async throws {
        let root = try root()
        defer { try? FileManager.default.removeItem(at: root) }
        let input = LibraryBackupInput(document: document(), audio: [])
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try LibraryBackupBuilder.build([input], includeAudio: false, sourceDevice: "Fixture", root: root)
        }
        do { _ = try await task.value; Issue.record("Cancelamento ignorado") }
        catch is CancellationError { }
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
    }

    @Test @MainActor func controllerRejectsCaptureAndLibraryChangesBeforePublication() async throws {
        let root = try root()
        defer { try? FileManager.default.removeItem(at: root) }
        let controller = LibraryBackupController()
        let first = LibraryBackupInput(document: document(), audio: [])
        controller.start(includeAudio: false, sourceDevice: "Fixture", root: root, captureIsActive: { true }) { [first] }
        #expect(!controller.isPreparing && controller.preparedURL == nil)
        var calls = 0
        controller.start(includeAudio: false, sourceDevice: "Fixture", root: root, captureIsActive: { false }) {
            calls += 1
            return calls == 1 ? [first] : []
        }
        let deadline = ContinuousClock.now + .seconds(5)
        while controller.isPreparing && ContinuousClock.now < deadline { await Task.yield() }
        #expect(!controller.isPreparing && controller.preparedURL == nil)
        #expect(controller.errorMessage == LibraryBackupError.sourceChanged.localizedDescription)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
    }

    @Test @MainActor func phoneSnapshotPreservesAllVersionsWithoutOperationalSecrets() throws {
        let schema = Schema([Recording.self, AudioAsset.self, Transcript.self, TranscriptSegment.self,
            Speaker.self, MeetingAnalysis.self, AnalysisItem.self, ProcessingJob.self, ProcessingResult.self])
        let container = try ModelContainer(for: schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        defer { withExtendedLifetime(container) {} }
        let context = ModelContext(container)
        let recording = Recording(title: "Teste", duration: 10, originalAudioPath: "not-required.m4a")
        context.insert(recording)
        let transcript = Transcript(languageIdentifier: "pt-BR", engine: "Fixture", engineVersion: "1", text: "Texto")
        recording.transcripts.append(transcript)
        let analysis = MeetingAnalysis(summary: "Resumo", sourceTranscriptID: transcript.id)
        recording.analyses.append(analysis)
        let job = ProcessingJob(recording: recording, profile: .balanced, shouldPreferMac: false)
        recording.processingJobs.append(job)
        job.results.append(ProcessingResult(kind: .initial, transcript: "Texto", summary: "Resumo"))
        job.results.append(ProcessingResult(kind: .refined, transcript: "Texto", summary: "Resumo refinado"))
        try context.save()
        let input = try #require(PhoneLibraryBackup.inputs(recordings: [recording], includeAudio: false).first)
        #expect(input.document.transcripts.count == 1 && input.document.analyses.count == 1 && input.document.results.count == 2)
        let text = String(decoding: try LibraryBackupBuilder.encoder().encode(input.document), as: UTF8.self)
        for field in ["originalAudioPath", "organizerReceipts", "diarizationCheckpointData", "cloudMetadataStateData"] { #expect(!text.contains(field)) }
    }

    @Test @MainActor func importedAudioAndOriginalSourceAreIncludedInBackup() throws {
        let support = try root()
        defer { try? FileManager.default.removeItem(at: support) }
        let directory = support.appendingPathComponent("ImportedAudio/\(UUID().uuidString.lowercased())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let source = Data([5, 9, 2]), audio = Data([8, 4, 1])
        try source.write(to: directory.appendingPathComponent("source.mp3"))
        try audio.write(to: directory.appendingPathComponent("audio.m4a"))
        let checksum = SHA256.hash(data: source).map { String(format: "%02x", $0) }.joined()
        try JSONSerialization.data(withJSONObject: ["sourceExtension": "mp3", "sourceHash": checksum,
            "sourceBytes": source.count]).write(to: directory.appendingPathComponent("import.json"))
        let container = try ModelContainer(for: Recording.self, AudioAsset.self, Transcript.self, TranscriptSegment.self,
            Speaker.self, MeetingAnalysis.self, AnalysisItem.self, ProcessingJob.self, ProcessingResult.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        defer { withExtendedLifetime(container) {} }
        let context = ModelContext(container)
        let recording = Recording(title: "Imported fixture", duration: 10,
            originalAudioPath: directory.appendingPathComponent("audio.m4a").path)
        context.insert(recording); try context.save()
        let input = try #require(PhoneLibraryBackup.inputs(recordings: [recording], includeAudio: true, supportRoot: support).first)
        #expect(Set(input.audio.map(\.relativeName)) == ["audio.m4a", "originals/source.mp3", "originals/import.json"])
        let zip = try LibraryBackupBuilder.build([input], includeAudio: true, sourceDevice: "Fixture", root: support.appendingPathComponent("exports"))
        #expect(try LibraryBackupInspector.inspect(zip).includesAudio)
        #expect(try Data(contentsOf: directory.appendingPathComponent("source.mp3")) == source)
    }

    @Test @MainActor func removingPreparedCopyPreservesSavedCopyAndOtherBackups() async throws {
        let root = try root()
        defer { try? FileManager.default.removeItem(at: root) }
        let input = LibraryBackupInput(document: document(), audio: [])
        let other = try LibraryBackupBuilder.build([input], includeAudio: false, sourceDevice: "Fixture", root: root)
        let controller = LibraryBackupController()
        controller.start(includeAudio: false, sourceDevice: "Fixture", root: root, captureIsActive: { false }) { [input] }
        let deadline = ContinuousClock.now + .seconds(5)
        while controller.isPreparing && ContinuousClock.now < deadline { await Task.yield() }
        let prepared = try #require(controller.preparedURL)
        let saved = root.appendingPathComponent("saved.zip")
        try FileManager.default.copyItem(at: prepared, to: saved)
        controller.discardPrepared()
        #expect(controller.preparedURL == nil && controller.errorMessage == nil)
        #expect(!FileManager.default.fileExists(atPath: prepared.path))
        #expect(FileManager.default.fileExists(atPath: saved.path))
        #expect(FileManager.default.fileExists(atPath: other.path))
    }
}
