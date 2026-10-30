import Foundation
import SwiftData
import AVFAudio
import Testing
@testable import Prometheus

@MainActor struct PhoneLibraryRestoreTests {
    private struct Fixture {
        let root: URL, support: URL, archive: URL
        let sourceID: UUID, transcriptID: UUID, speakerID: UUID
        let bytes: Data
        let stage: LibraryBackupStage
        func cleanup() { try? FileManager.default.removeItem(at: root) }
    }
    private func container() throws -> ModelContainer {
        try ModelContainer(for: Recording.self, AudioAsset.self, Transcript.self, TranscriptSegment.self,
            Speaker.self, MeetingAnalysis.self, AnalysisItem.self, ProcessingJob.self, ProcessingResult.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
    }
    private func fixture(parts: Bool = false, withTranscript: Bool = true) throws -> Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("restore-test-\(UUID())")
        let manager = FileManager.default
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        let source = root.appendingPathComponent("source.m4a")
        do {
            let file = try AVAudioFile(forWriting: source, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 32_000])
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 16_000))
            buffer.frameLength = 16_000
            let values = try #require(buffer.floatChannelData?[0])
            for index in 0..<16_000 { values[index] = sin(Float(index) * 0.15) * 0.1 }
            try file.write(from: buffer)
        }
        let id = UUID(), transcriptID = UUID(), speakerID = UUID()
        let transcript = CloudTranscript(id: transcriptID, languageIdentifier: "pt-BR", engine: "Fixture", engineVersion: "1",
            text: "Vamos revisar o relatório amanhã.", segments: [.init(id: UUID(), startTime: 0, endTime: 1,
                text: "Vamos revisar o relatório amanhã.", speakerID: speakerID, confidence: 0.9)])
        let analysis = CloudMeetingAnalysis(id: UUID(), summary: "Revisão do relatório.", items: [
            .init(id: UUID(), kind: "keyPoint", text: "Revisar relatório", sourceTimestamp: 0, assignee: nil, dueDate: nil)])
        let doc = LibraryBackupDocument(recordingID: id, title: "Reunião sintética recuperada", createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            startedAt: nil, endedAt: nil, duration: 1, timeZoneIdentifier: "America/Sao_Paulo", notes: "Anotação preservada",
            transcripts: withTranscript ? [transcript] : [], speakers: [.init(id: speakerID, displayName: "Ana", localLabel: "Voz 1", manuallyAdjusted: true)],
            analyses: withTranscript ? [.init(sourceTranscriptID: transcriptID, createdAt: nil, engineVersion: nil, value: analysis)] : [],
            results: withTranscript ? [.init(id: UUID(), createdAt: .now, kind: "initial", sourceTranscriptID: transcriptID,
                transcript: transcript.text, summary: analysis.summary, profile: "balanced")] : [], selectedTranscriptID: withTranscript ? transcriptID : nil)
        var audio: [LibraryBackupInput.Audio] = [.init(relativeName: "audio.m4a", source: source, allowedRoot: root)]
        if parts {
            let directory = root.appendingPathComponent("parts")
            try manager.createDirectory(at: directory, withIntermediateDirectories: true)
            let name = "part-\(UUID().uuidString).m4a"
            try manager.copyItem(at: source, to: directory.appendingPathComponent(name))
            try M4AContinuationManifest(sessionID: UUID(), createdAt: .now, partNames: [name], events: []).write(directory)
            for path in [name, M4AContinuationManifest.fileName] {
                audio.append(.init(relativeName: "parts/" + path, source: directory.appendingPathComponent(path), allowedRoot: root))
            }
        }
        let archive = try LibraryBackupBuilder.build([.init(document: doc, audio: audio)], includeAudio: true,
            sourceDevice: "Fixture", root: root.appendingPathComponent("exports"))
        let support = root.appendingPathComponent("Support")
        let stage = try LibraryBackupInspector.stage(archive, beneath: PhoneLibraryRestore.stageRoot(support))
        return .init(root: root, support: support, archive: archive, sourceID: id, transcriptID: transcriptID,
            speakerID: speakerID, bytes: try Data(contentsOf: source), stage: stage)
    }

    @Test func importsAudioModelsAndNamesWithoutReusingIDsOrStartingJobs() throws {
        let fixture = try fixture(parts: true); defer { fixture.cleanup() }
        let container = try container(), context = container.mainContext
        let plan = try PhoneLibraryRestore.plan(stage: fixture.stage, in: context, support: fixture.support)
        let validated = try PhoneLibraryRestore.validateAudio(plan)
        #expect(try PhoneLibraryRestore.commit(validated, in: context, support: fixture.support, captureIsActive: { false }) == 1)
        let model = try #require(context.fetch(FetchDescriptor<Recording>()).first)
        #expect(model.id != fixture.sourceID && model.notes == "Anotação preservada")
        let restoredBytes = try Data(contentsOf: model.originalAudioURL)
        #expect(model.hasOriginalAudio && restoredBytes == fixture.bytes)
        #expect(model.transcripts.count == 1 && model.transcripts[0].id != fixture.transcriptID)
        #expect(model.speakers.count == 1 && model.speakers[0].displayName == "Ana")
        #expect(model.speakers[0].id != fixture.speakerID && model.transcripts[0].segments[0].speakerID == model.speakers[0].id)
        #expect(model.analyses.first?.sourceTranscriptID == model.transcripts.first?.id)
        #expect(model.processingJobs.allSatisfy { $0.state == .completed && !$0.shouldPreferMac })
        #expect(FileManager.default.fileExists(atPath: model.originalAudioURL.appendingPathExtension("parts").path))
        #expect(try Data(contentsOf: fixture.archive).count > fixture.bytes.count)
        let fresh = ModelContext(container)
        #expect(try fresh.fetchCount(FetchDescriptor<Recording>()) == 1)
        try fixture.stage.discard(beneath: PhoneLibraryRestore.stageRoot(fixture.support))
    }
    @Test func repeatBackupAndExistingChecksumAreSkipped() throws {
        let fixture = try fixture(); defer { fixture.cleanup() }
        let container = try container(), context = container.mainContext
        let plan = try PhoneLibraryRestore.plan(stage: fixture.stage, in: context, support: fixture.support)
        _ = try PhoneLibraryRestore.commit(PhoneLibraryRestore.validateAudio(plan), in: context, support: fixture.support, captureIsActive: { false })
        let nextStage = try LibraryBackupInspector.stage(fixture.archive, beneath: PhoneLibraryRestore.stageRoot(fixture.support))
        let next = try PhoneLibraryRestore.plan(stage: nextStage, in: context, support: fixture.support)
        #expect(next.items.isEmpty && next.skippedCount == 1)
        #expect(try context.fetchCount(FetchDescriptor<Recording>()) == 1)
        let model = try #require(context.fetch(FetchDescriptor<Recording>()).first)
        model.notes = "Edição posterior"; try context.save()
        _ = try PhoneLibraryRestore.commit(PhoneLibraryRestore.validateAudio(next), in: context, support: fixture.support, captureIsActive: { false })
        #expect(model.notes == "Edição posterior")
    }
    @Test func changedLibraryRequiresNewReviewAndDoesNotTouchOriginal() throws {
        let fixture = try fixture(); defer { fixture.cleanup() }
        let container = try container(), context = container.mainContext
        let plan = try PhoneLibraryRestore.plan(stage: fixture.stage, in: context, support: fixture.support)
        let validated = try PhoneLibraryRestore.validateAudio(plan)
        let existing = Recording(title: "Não sobrescrever", duration: 1, originalAudioPath: "unrelated.m4a")
        existing.id = fixture.sourceID; context.insert(existing); try context.save()
        #expect(throws: LibraryRestoreError.self) { try PhoneLibraryRestore.commit(validated, in: context, support: fixture.support, captureIsActive: { false }) }
        #expect(existing.title == "Não sobrescrever")
        #expect(try context.fetchCount(FetchDescriptor<Recording>()) == 1)
    }
    @Test func saveFailureRollsBackOnlyNewModelsAndOwnAudio() throws {
        let fixture = try fixture(); defer { fixture.cleanup() }
        let container = try container(), context = container.mainContext
        let existing = Recording(title: "Preservar", duration: 2, originalAudioPath: "old.m4a")
        context.insert(existing); try context.save()
        let plan = try PhoneLibraryRestore.plan(stage: fixture.stage, in: context, support: fixture.support)
        let validated = try PhoneLibraryRestore.validateAudio(plan)
        #expect(throws: LibraryRestoreError.self) {
            try PhoneLibraryRestore.commit(validated, in: context, support: fixture.support, captureIsActive: { false },
                beforeSave: { throw LibraryRestoreError.recovery })
        }
        #expect(try context.fetchCount(FetchDescriptor<Recording>()) == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: PhoneLibraryRestore.audioRoot(fixture.support).path).isEmpty)
        #expect(FileManager.default.fileExists(atPath: fixture.archive.path))
    }
    @Test func dirtyContextAndActiveCaptureAreNeverRolledBack() throws {
        let fixture = try fixture(); defer { fixture.cleanup() }
        let container = try container(), context = container.mainContext
        let validated = try PhoneLibraryRestore.validateAudio(PhoneLibraryRestore.plan(stage: fixture.stage, in: context, support: fixture.support))
        #expect(throws: LibraryRestoreError.self) { try PhoneLibraryRestore.commit(validated, in: context, support: fixture.support, captureIsActive: { true }) }
        let pending = Recording(title: "Edição pendente", duration: 1, originalAudioPath: "pending")
        context.insert(pending)
        #expect(throws: LibraryRestoreError.self) { try PhoneLibraryRestore.commit(validated, in: context, support: fixture.support, captureIsActive: { false }) }
        #expect(context.hasChanges && pending.modelContext != nil)
    }
    @Test func restoredAudioWithoutTranscriptDoesNotEnterAutomaticQueue() throws {
        let fixture = try fixture(withTranscript: false); defer { fixture.cleanup() }
        let container = try container(), context = container.mainContext
        let plan = try PhoneLibraryRestore.plan(stage: fixture.stage, in: context, support: fixture.support)
        _ = try PhoneLibraryRestore.commit(PhoneLibraryRestore.validateAudio(plan), in: context, support: fixture.support, captureIsActive: { false })
        let job = try #require(context.fetch(FetchDescriptor<Recording>()).first?.processingJobs.first)
        #expect(job.state == .failed && job.lastErrorRetryable == false)
        #expect(!ProcessingJobResumePolicy.shouldAutomaticallyResume(state: job.state, errorIsRetryable: false, pipelineVersion: job.pipelineVersion, automaticResumeAttempts: 0))
    }
    @Test func recoveryCleansUncommittedFilesButNeverAnExistingRecording() throws {
        let fixture = try fixture(); defer { fixture.cleanup() }
        let container = try container(), context = container.mainContext
        let plan = try PhoneLibraryRestore.plan(stage: fixture.stage, in: context, support: fixture.support)
        let manager = FileManager.default, folder = PhoneLibraryRestore.journalRoot(fixture.support).appendingPathComponent(plan.id.uuidString)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        try manager.createDirectory(at: PhoneLibraryRestore.audioRoot(fixture.support), withIntermediateDirectories: true)
        let destination = PhoneLibraryRestore.audioRoot(fixture.support).appendingPathComponent(try #require(plan.items.first).fileName)
        try fixture.bytes.write(to: destination)
        let sentinel = PhoneLibraryRestore.audioRoot(fixture.support).appendingPathComponent("unrelated.m4a")
        try Data([1, 2]).write(to: sentinel)
        try LibraryBackupBuilder.encoder().encode(LibraryRestoreReceipt(id: plan.id, items: plan.items)).write(to: folder.appendingPathComponent("receipt.json"))
        try PhoneLibraryRestore.recover(in: context, support: fixture.support)
        #expect(!manager.fileExists(atPath: destination.path) && manager.fileExists(atPath: sentinel.path))
    }
    @Test func existingDestinationIsNotOverwritten() throws {
        let fixture = try fixture(); defer { fixture.cleanup() }
        let container = try container(), context = container.mainContext
        let plan = try PhoneLibraryRestore.plan(stage: fixture.stage, in: context, support: fixture.support)
        let validated = try PhoneLibraryRestore.validateAudio(plan)
        let root = PhoneLibraryRestore.audioRoot(fixture.support)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let destination = root.appendingPathComponent(try #require(plan.items.first).fileName)
        try Data([7, 8, 9]).write(to: destination)
        #expect(throws: (any Error).self) { try PhoneLibraryRestore.commit(validated, in: context, support: fixture.support, captureIsActive: { false }) }
        #expect(try Data(contentsOf: destination) == Data([7, 8, 9]))
        #expect(try context.fetchCount(FetchDescriptor<Recording>()) == 0)
    }
    @Test func preparedReceiptAfterSuccessfulSaveRecoversWithoutDeletingAudio() throws {
        let fixture = try fixture(); defer { fixture.cleanup() }
        let container = try container(), context = container.mainContext
        let plan = try PhoneLibraryRestore.plan(stage: fixture.stage, in: context, support: fixture.support)
        _ = try PhoneLibraryRestore.commit(PhoneLibraryRestore.validateAudio(plan), in: context, support: fixture.support, captureIsActive: { false })
        let receiptURL = PhoneLibraryRestore.journalRoot(fixture.support).appendingPathComponent(plan.id.uuidString).appendingPathComponent("receipt.json")
        try LibraryBackupBuilder.encoder().encode(LibraryRestoreReceipt(id: plan.id, items: plan.items)).write(to: receiptURL, options: .atomic)
        try PhoneLibraryRestore.recover(in: context, support: fixture.support)
        let model = try #require(context.fetch(FetchDescriptor<Recording>()).first)
        #expect(model.hasOriginalAudio && model.id == plan.items.first?.id)
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        #expect(try decoder.decode(LibraryRestoreReceipt.self, from: Data(contentsOf: receiptURL)).completed)
    }
    @Test func invalidAudioNeverReachesDatabase() throws {
        let fixture = try fixture(); defer { fixture.cleanup() }
        let container = try container(), context = container.mainContext
        let plan = try PhoneLibraryRestore.plan(stage: fixture.stage, in: context, support: fixture.support)
        let audio = fixture.stage.directory.appendingPathComponent("recordings/\(fixture.sourceID.uuidString.lowercased())/audio.m4a")
        try Data("não é um áudio".utf8).write(to: audio)
        #expect(throws: (any Error).self) { try PhoneLibraryRestore.validateAudio(plan) }
        #expect(try context.fetchCount(FetchDescriptor<Recording>()) == 0)
    }
    @Test func ambiguousFailureAfterSavePreservesCommittedAudioAndRecovers() throws {
        let fixture = try fixture(); defer { fixture.cleanup() }
        let container = try container(), context = container.mainContext
        let plan = try PhoneLibraryRestore.plan(stage: fixture.stage, in: context, support: fixture.support)
        let validated = try PhoneLibraryRestore.validateAudio(plan)
        #expect(throws: LibraryRestoreError.self) {
            try PhoneLibraryRestore.commit(validated, in: context, support: fixture.support, captureIsActive: { false },
                afterSave: { throw LibraryRestoreError.recovery })
        }
        let check = ModelContext(container)
        let model = try #require(check.fetch(FetchDescriptor<Recording>()).first)
        #expect(model.hasOriginalAudio)
        try PhoneLibraryRestore.recover(in: context, support: fixture.support)
        #expect(try context.fetchCount(FetchDescriptor<Recording>()) == 1)
    }
    @Test func expiredStagingCleanupIsRestrictedAndDoesNotFollowLinks() throws {
        let fixture = try fixture(); defer { fixture.cleanup() }
        let root = PhoneLibraryRestore.stageRoot(fixture.support), manager = FileManager.default
        let unrelated = root.appendingPathComponent("user-folder")
        try manager.createDirectory(at: unrelated, withIntermediateDirectories: true)
        let sentinel = unrelated.appendingPathComponent("keep"); try Data([1]).write(to: sentinel)
        let link = root.appendingPathComponent(UUID().uuidString)
        try manager.createSymbolicLink(at: link, withDestinationURL: unrelated)
        LibraryBackupStage.cleanupExpired(beneath: root, now: .now.addingTimeInterval(90_000))
        #expect(!manager.fileExists(atPath: fixture.stage.directory.path))
        #expect(manager.fileExists(atPath: sentinel.path) && manager.fileExists(atPath: link.path))
        #expect(manager.fileExists(atPath: fixture.archive.path))
    }
    @Test func controllerCancellationAndStaleConfirmationNeverImport() async throws {
        let fixture = try fixture(); defer { fixture.cleanup() }
        let container = try container(), context = container.mainContext
        let controller = PhoneLibraryRestoreController()
        controller.prepare(fixture.archive, in: context, support: fixture.support, captureIsActive: { false })
        controller.cancel()
        var deadline = ContinuousClock.now + .seconds(5)
        while controller.isWorking && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!controller.isWorking && controller.prepared == nil)
        #expect(try context.fetchCount(FetchDescriptor<Recording>()) == 0)
        controller.prepare(fixture.archive, in: context, support: fixture.support, captureIsActive: { false })
        deadline = ContinuousClock.now + .seconds(5)
        while controller.isWorking && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        let prepared = try #require(controller.prepared)
        controller.restore(expectedID: UUID(), in: context, captureIsActive: { false })
        #expect(try context.fetchCount(FetchDescriptor<Recording>()) == 0)
        controller.discard()
        #expect(!FileManager.default.fileExists(atPath: prepared.review.stage.directory.path))
        #expect(FileManager.default.fileExists(atPath: fixture.archive.path))
    }
}
