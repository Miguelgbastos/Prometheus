import AVFAudio
import Foundation
import SwiftData
import Testing
@testable import Prometheus

@MainActor
struct CaptureSaveRecoveryTests {
    private func folder() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("capture-save-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func container() throws -> ModelContainer {
        try ModelContainer(for: Recording.self, AudioAsset.self, Transcript.self, TranscriptSegment.self,
                           Speaker.self, MeetingAnalysis.self, AnalysisItem.self, ProcessingJob.self, ProcessingResult.self,
                           configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
    }

    private func audio(in root: URL) throws -> URL {
        let url = root.appendingPathComponent("synthetic.caf")
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_000))
        buffer.frameLength = 16_000
        for i in 0..<16_000 { buffer.floatChannelData![0][i] = Float(sin(Double(i) * 0.1) * 0.1) }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
        return url
    }

    private func journal(at destination: URL, audio: URL, session: UUID) throws {
        let data = try JSONSerialization.data(withJSONObject: ["url": audio.absoluteString,
            "createdAt": Date.now.timeIntervalSinceReferenceDate, "sessionID": session.uuidString])
        try data.write(to: destination)
    }

    @Test func saveFailureCanRetryWithoutLosingAudioOrCreatingDuplicates() throws {
        let root = try folder(); defer { try? FileManager.default.removeItem(at: root) }
        let url = try audio(in: root), original = try Data(contentsOf: url)
        let db = try container(), context = db.mainContext
        let draft = RecordingDraft(url: url, duration: 1, createdAt: .now)
        var commits = 0
        #expect(throws: CocoaError.self) {
            try RecordingDraftPersistence.save(draft, title: "Synthetic", in: context) {
                commits += 1
                throw CocoaError(.fileWriteOutOfSpace)
            }
        }
        #expect(try Data(contentsOf: url) == original)
        #expect(try context.fetchCount(FetchDescriptor<Recording>()) == 0)
        #expect(try context.fetchCount(FetchDescriptor<AudioAsset>()) == 0)
        let saved = try RecordingDraftPersistence.save(draft, title: "Synthetic", in: context)
        #expect(saved.inserted)
        let repeated = try RecordingDraftPersistence.save(draft, title: "Changed", in: context) { commits += 1 }
        #expect(!repeated.inserted && repeated.recording.id == saved.recording.id)
        #expect(repeated.recording.title == "Synthetic" && commits == 1)
        #expect(try context.fetchCount(FetchDescriptor<Recording>()) == 1)
        #expect(try context.fetchCount(FetchDescriptor<AudioAsset>()) == 1)
    }

    @Test func invalidAudioCannotBecomeSuccessfulLibraryEntry() throws {
        let root = try folder(); defer { try? FileManager.default.removeItem(at: root) }
        let db = try container(), url = try audio(in: root)
        for duration in [0, -1, .nan, .infinity] {
            let draft = RecordingDraft(url: url, duration: duration, createdAt: .now)
            #expect(throws: RecordingDraftPersistence.Failure.self) {
                try RecordingDraftPersistence.save(draft, title: "Synthetic", in: db.mainContext)
            }
        }
        let missing = RecordingDraft(url: root.appendingPathComponent("missing.caf"), duration: 1, createdAt: .now)
        #expect(throws: RecordingDraftPersistence.Failure.self) {
            try RecordingDraftPersistence.save(missing, title: "Synthetic", in: db.mainContext)
        }
        #expect(try db.mainContext.fetchCount(FetchDescriptor<Recording>()) == 0)
    }

    #if os(iOS)
    @Test func unsavedDraftBlocksNewCaptureAndSurvivesViewRecovery() async throws {
        let engine = RecordingEngine()
        let draft = RecordingDraft(url: URL(fileURLWithPath: "/synthetic-only.caf"), duration: 1, createdAt: .now)
        engine.preserveUnsavedDraft(draft)
        engine.recoverAfterLaunch()
        #expect(engine.recoverableDraft == draft)
        await engine.start() // Deve sair antes de pedir permissão/ativar microfone.
        #expect(engine.state == .idle && engine.recoverableDraft == draft)
        #expect(engine.statusNotice != nil)
    }
    #endif

    @Test func malformedAndMissingAudioJournalsArePreserved() throws {
        let root = try folder(); defer { try? FileManager.default.removeItem(at: root) }
        let checkpoint = root.appendingPathComponent("journal.json")
        let malformed = Data("{incomplete".utf8)
        try malformed.write(to: checkpoint)
        #expect(RecordingRecoveryManager.recoverableDraft(journalURL: checkpoint) == nil)
        #expect(try Data(contentsOf: checkpoint) == malformed)
        try journal(at: checkpoint, audio: root.appendingPathComponent("missing.caf"), session: UUID())
        let before = try Data(contentsOf: checkpoint)
        #expect(RecordingRecoveryManager.recoverableDraft(journalURL: checkpoint) == nil)
        #expect(try Data(contentsOf: checkpoint) == before)
    }

    @Test func recoveryUsesRelocatedAudioAndKeepsSessionIdentity() throws {
        let root = try folder(); defer { try? FileManager.default.removeItem(at: root) }
        let url = try audio(in: root), checkpoint = root.appendingPathComponent("journal.json"), session = UUID()
        try journal(at: checkpoint, audio: URL(fileURLWithPath: "/old-sandbox/synthetic.caf"), session: session)
        let recovered = try #require(RecordingRecoveryManager.recoverableDraft(journalURL: checkpoint, resolveURL: { _ in url }))
        #expect(recovered.url == url && recovered.sessionID == session)
        #expect(abs(recovered.duration - 1) < 0.01)
        #expect(FileManager.default.fileExists(atPath: checkpoint.path))
    }

    @Test func unreadableAudioDoesNotReturnFalseZeroDurationSuccess() throws {
        let root = try folder(); defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("broken.m4a"), checkpoint = root.appendingPathComponent("journal.json")
        let bytes = Data("not audio".utf8); try bytes.write(to: url)
        try journal(at: checkpoint, audio: url, session: UUID())
        #expect(RecordingRecoveryManager.recoverableDraft(journalURL: checkpoint) == nil)
        #expect(try Data(contentsOf: url) == bytes)
        #expect(FileManager.default.fileExists(atPath: checkpoint.path))
    }

    @Test func legacySandboxPathIsResolvedAndOnlyMatchingJournalIsCleared() throws {
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                  appropriateFor: nil, create: true)
        let name = "capture-relocation-\(UUID())"
        let root = support.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = try audio(in: root), checkpoint = root.appendingPathComponent("journal.json"), session = UUID()
        let legacy = URL(fileURLWithPath: "/old-container/Library/Application Support/\(name)/synthetic.caf")
        try journal(at: checkpoint, audio: legacy, session: session)
        let recovered = try #require(RecordingRecoveryManager.recoverableDraft(journalURL: checkpoint))
        #expect(recovered.url.standardizedFileURL == url.standardizedFileURL)
        RecordingRecoveryManager.clearJournal(at: checkpoint, matching: root.appendingPathComponent("other.caf"))
        #expect(FileManager.default.fileExists(atPath: checkpoint.path))
        RecordingRecoveryManager.clearJournal(at: checkpoint, matching: url)
        #expect(!FileManager.default.fileExists(atPath: checkpoint.path))
        #expect(FileManager.default.fileExists(atPath: url.path))
    }

    @Test func successfulOtherSaveCannotClearMalformedRecoveryEvidence() throws {
        let root = try folder(); defer { try? FileManager.default.removeItem(at: root) }
        let checkpoint = root.appendingPathComponent("journal.json"), bytes = Data("{unfinished".utf8)
        try bytes.write(to: checkpoint)
        RecordingRecoveryManager.clearJournal(at: checkpoint, matching: root.appendingPathComponent("other.caf"))
        #expect(try Data(contentsOf: checkpoint) == bytes)
    }

    @Test func diagnosticHistoryIsBoundedAndContainsNoPrivateErrorMessage() throws {
        let root = try folder(); defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("failures.json")
        let secret = "private title and audio path"
        for code in 0..<70 {
            CaptureFailureDiagnostics.record(.librarySave,
                error: NSError(domain: NSCocoaErrorDomain, code: code, userInfo: [NSLocalizedDescriptionKey: secret]),
                destination: url)
        }
        let bytes = try Data(contentsOf: url)
        let entries = try JSONDecoder().decode([CaptureFailureDiagnostics.Entry].self, from: bytes)
        #expect(entries.count == 64 && entries.first?.code == 6 && entries.last?.code == 69)
        #expect(!String(decoding: bytes, as: UTF8.self).contains(secret))
        CaptureFailureDiagnostics.record(.librarySave, error: NSError(domain: secret, code: 1), destination: url)
        let sanitized = try Data(contentsOf: url)
        #expect(!String(decoding: sanitized, as: UTF8.self).contains(secret))
        #expect(try JSONDecoder().decode([CaptureFailureDiagnostics.Entry].self, from: sanitized).last?.domain == "ApplicationError")
        let malformed = Data("{unfinished".utf8); try malformed.write(to: url)
        CaptureFailureDiagnostics.record(.librarySave, error: CocoaError(.fileWriteOutOfSpace), destination: url)
        #expect(try Data(contentsOf: url) == malformed)
    }
}
