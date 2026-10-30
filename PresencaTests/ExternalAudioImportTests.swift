import AVFoundation
import SwiftData
import Testing
import SwiftUI
import UIKit
import XCTest
@testable import Prometheus

@MainActor struct ExternalAudioImportTests {
    fileprivate func root() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("external-import-\(UUID())")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    fileprivate func fixture(_ root: URL, ext: String = "m4a") throws -> URL {
        let url = root.appendingPathComponent("Reunião externa.\(ext)")
        let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
        let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_000)!
        pcm.frameLength = 16_000
        for index in 0..<16_000 { pcm.floatChannelData![0][index] = Float(sin(Double(index) * 2 * .pi * 440 / 16_000) * 0.2) }
        let settings: [String: Any] = ext == "m4a"
            ? [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1]
            : [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1,
               AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: ext == "aiff"]
        let file = try AVAudioFile(forWriting: url, settings: settings)
        try file.write(from: pcm)
        return url
    }
    private func context() throws -> ModelContext {
        let container = try ModelContainer(for: Recording.self, AudioAsset.self, Transcript.self, TranscriptSegment.self,
            Speaker.self, MeetingAnalysis.self, AnalysisItem.self, ProcessingJob.self, ProcessingResult.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        return ModelContext(container)
    }

    @Test func aacM4AIsCopiedByteForByteAndPublicationIsIdempotent() async throws {
        let root = try root(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try fixture(root)
        let original = try Data(contentsOf: source)
        let prepared = try await ExternalAudioImport.prepare(source, root: root.appendingPathComponent("Staging"))
        #expect(!prepared.manifest.converted)
        #expect(prepared.manifest.sourceHash == prepared.manifest.audioHash)
        let published = try await ExternalAudioImport.publish(prepared, beneath: root.appendingPathComponent("Library"))
        let repeated = try await ExternalAudioImport.publish(prepared, beneath: root.appendingPathComponent("Library"))
        #expect(repeated == published)
        #expect(try Data(contentsOf: source) == original)
        #expect(try Data(contentsOf: published.appendingPathComponent("audio.m4a")) == original)
        #expect(ExternalAudioImport.localSourceURL(beside: published.appendingPathComponent("audio.m4a")) != nil)
        try ExternalAudioImport.discard(prepared)
        #expect(FileManager.default.fileExists(atPath: source.path))
    }

    @Test(arguments: ["wav", "aiff", "caf"])
    func pcmFormatsKeepSourceAndProduceAudibleAAC(_ ext: String) async throws {
        let root = try root(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try fixture(root, ext: ext), original = try Data(contentsOf: source)
        let value = try await ExternalAudioImport.prepare(source, root: root.appendingPathComponent("Staging"))
        #expect(value.manifest.converted && value.manifest.sourceHash != value.manifest.audioHash)
        #expect(try Data(contentsOf: value.directory.appendingPathComponent("source.\(ext)")) == original)
        let audio = try AVAudioFile(forReading: value.audioURL)
        #expect(abs(Double(audio.length) / audio.processingFormat.sampleRate - 1) < 0.1)
        let pcm = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: AVAudioFrameCount(audio.length))!
        try audio.read(into: pcm)
        var energy: Float = 0
        for index in 0..<Int(pcm.frameLength) { energy += abs(pcm.floatChannelData![0][index]) }
        #expect(energy > 1)
        #expect(try Data(contentsOf: source) == original)
    }

    @Test func damagedEmptyUnsupportedAndSymlinkAreRejected() async throws {
        let root = try root(); defer { try? FileManager.default.removeItem(at: root) }
        let valid = try fixture(root)
        let invalid = root.appendingPathComponent("danificado.wav")
        try Data("not audio".utf8).write(to: invalid)
        let empty = root.appendingPathComponent("vazio.m4a"); try Data().write(to: empty)
        let link = root.appendingPathComponent("link.m4a")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: valid)
        for url in [invalid, empty, link, root.appendingPathComponent("arquivo.txt")] {
            do { _ = try await ExternalAudioImport.prepare(url, root: root.appendingPathComponent("Staging")); Issue.record("Accepted \(url.lastPathComponent)") }
            catch {}
        }
        let staged = (try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Staging").path)) ?? []
        #expect(staged.isEmpty)
    }

    @Test func sizeLimitAndCancellationDoNotLeaveReadyImports() async throws {
        let root = try root(); defer { try? FileManager.default.removeItem(at: root) }
        let large = root.appendingPathComponent("grande.wav")
        FileManager.default.createFile(atPath: large.path, contents: nil)
        let handle = try FileHandle(forWritingTo: large)
        try handle.truncate(atOffset: UInt64(ExternalAudioImport.maximumBytes + 1)); try handle.close()
        do { _ = try await ExternalAudioImport.prepare(large); Issue.record("Accepted oversized audio") }
        catch ExternalAudioImportError.tooLarge {}
        let source = try fixture(root)
        let staging = root.appendingPathComponent("Cancelled")
        let task = Task { try await ExternalAudioImport.prepare(source, root: staging) }
        task.cancel()
        do { _ = try await task.value; Issue.record("Ignored cancellation") } catch is CancellationError {}
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: staging.path)) ?? []).isEmpty)
    }

    @Test func editedStagingCannotPublishAndExistingDestinationIsNotOverwritten() async throws {
        let root = try root(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try fixture(root), stage = try await ExternalAudioImport.prepare(source, root: root.appendingPathComponent("Staging"))
        let destination = root.appendingPathComponent("Library")
        let url = try await ExternalAudioImport.publish(stage, beneath: destination)
        let original = try Data(contentsOf: url.appendingPathComponent("audio.m4a"))
        try Data([1, 2, 3]).write(to: stage.audioURL)
        let otherRoot = root.appendingPathComponent("Other")
        do { _ = try await ExternalAudioImport.publish(stage, beneath: otherRoot); Issue.record("Published changed audio") }
        catch ExternalAudioImportError.changed {}
        #expect(!FileManager.default.fileExists(atPath: otherRoot.appendingPathComponent(stage.id.uuidString.lowercased()).path))
        #expect(try Data(contentsOf: url.appendingPathComponent("audio.m4a")) == original)
    }

    @Test func phoneCommitPreservesDateAndDeduplicatesFreshPreparation() async throws {
        let root = try root(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try fixture(root), context = try context()
        let stage = try await ExternalAudioImport.prepare(source, root: root.appendingPathComponent("Staging"))
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let record = try await PhoneExternalAudioImport.commit(stage, title: "Reunião importada", date: date, context: context,
            captureIsActive: { false }, root: root.appendingPathComponent("Library"))
        let secondStage = try await ExternalAudioImport.prepare(source, root: root.appendingPathComponent("Staging"))
        let repeated = try await PhoneExternalAudioImport.commit(secondStage, title: "Não sobrescrever", date: .now, context: context,
            captureIsActive: { false }, root: root.appendingPathComponent("Library"))
        #expect(record.id == repeated.id && repeated.title == "Reunião importada")
        #expect(record.createdAt == date && record.captureSessionID == stage.id)
        #expect(try context.fetchCount(FetchDescriptor<Recording>()) == 1)
        #expect(record.processingJobs.isEmpty && record.transcripts.isEmpty)
    }

    @Test func captureStartingDuringPublishPreventsDatabaseCommit() async throws {
        let root = try root(); defer { try? FileManager.default.removeItem(at: root) }
        let stage = try await ExternalAudioImport.prepare(fixture(root), root: root.appendingPathComponent("Staging"))
        let context = try context()
        var checks = 0
        do {
            _ = try await PhoneExternalAudioImport.commit(stage, title: "Bloqueada", date: .now, context: context,
                captureIsActive: { checks += 1; return checks > 1 }, root: root.appendingPathComponent("Library"))
            Issue.record("Imported during capture")
        } catch ExternalAudioImportError.captureActive {}
        #expect(try context.fetchCount(FetchDescriptor<Recording>()) == 0)
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("Library/\(stage.id.uuidString.lowercased())").path))
    }

    @Test func deletionRemovesImportedCopiesButNeverTheSelectedSource() async throws {
        let root = try root(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try fixture(root), original = try Data(contentsOf: source)
        let stage = try await ExternalAudioImport.prepare(source, root: root.appendingPathComponent("Stage"))
        let context = try context()
        let recording = try await PhoneExternalAudioImport.commit(stage, title: "Excluir fixture", date: .now,
            context: context, captureIsActive: { false })
        let directory = recording.originalAudioURL.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: directory) }
        let plan = try CloudRecordingTransferPlanner.plan(for: recording)
        #expect(plan.envelope.audio.format == "m4a" && plan.uploads.count == 1)
        #expect(plan.envelope.audio.artifacts.first?.remoteName == "audio.m4a")
        let cloud = CloudRecordingSyncCoordinator(transport: ExternalImportNoCloud(),
            deletionJournal: RecordingDeletionJournal(root: root.appendingPathComponent("Deletion")))
        try await cloud.deleteRecording(recording, in: context, enabled: false)
        #expect(try context.fetchCount(FetchDescriptor<Recording>()) == 0)
        #expect(!FileManager.default.fileExists(atPath: directory.path))
        #expect(try Data(contentsOf: source) == original)
    }
}

private actor ExternalImportNoCloud: PhoneCloudRecordingTransport {
    func isDeleted(_ id: UUID) -> Bool { false }
    func delete(_ entry: RecordingDeletionEntry) { preconditionFailure("Unexpected cloud deletion") }
    func upload(_ plan: CloudRecordingTransferPlan) { preconditionFailure("Unexpected cloud upload") }
    func uploadMetadata(_ envelope: CloudRecordingEnvelope) { preconditionFailure("Unexpected cloud upload") }
    func macRefinement(for id: UUID) -> CloudMacRefinement? { nil }
    func macSpeakerEdits(for id: UUID) -> CloudMacSpeakerEdits? { nil }
    func macTranscription(for id: UUID) -> CloudMacTranscription? { nil }
}

@MainActor final class ExternalAudioImportLayoutTests: XCTestCase {
    func testReviewRendersLightDarkAndAccessibilityWithoutCommitting() async throws {
        let fixtures = ExternalAudioImportTests()
        let root = try fixtures.root(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try fixtures.fixture(root)
        let scene = try await NativeAlertTestScene.connected(), previous = scene.keyWindow
        for (name, style, size): (String, UIUserInterfaceStyle, DynamicTypeSize) in [
            ("light", .light, .large), ("dark", .dark, .large), ("accessible", .light, .accessibility5)
        ] {
            let prepared = try await ExternalAudioImport.prepare(source, root: root.appendingPathComponent("Stage"))
            let controller = ExternalAudioImportController(prepared: prepared)
            let host = UIHostingController(rootView: ExternalAudioImportView(controller: controller, captureIsActive: { false }) { _, _, _ in
                XCTFail("Rendering must not import")
            }.environment(\.dynamicTypeSize, size))
            let window = UIWindow(windowScene: scene)
            window.rootViewController = host; window.overrideUserInterfaceStyle = style
            window.makeKeyAndVisible()
            try await Task.sleep(for: .milliseconds(300))
            host.view.layoutIfNeeded()
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            let attachment = XCTAttachment(image: image)
            attachment.name = "external-import-\(name)"; attachment.lifetime = .keepAlways; add(attachment)
            let output = FileManager.default.temporaryDirectory.appendingPathComponent("external-import-review")
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            try image.pngData()?.write(to: output.appendingPathComponent("\(name).png"))
            XCTAssertFalse(controller.committing); XCTAssertFalse(controller.preparing)
            window.isHidden = true; previous?.makeKeyAndVisible()
        }
    }
}
