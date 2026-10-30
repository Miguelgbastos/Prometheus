import CloudKit
import Foundation
import SwiftData
import Testing
@testable import Prometheus

private actor DeletionPhoneTransport: PhoneCloudRecordingTransport {
    var online = false
    var removed = Set<UUID>()
    var uploads = 0
    func setOnline() { online = true }
    func deleteCount() -> Int { removed.count }
    func uploadCount() -> Int { uploads }
    func isDeleted(_ id: UUID) throws -> Bool {
        guard online else { throw URLError(.notConnectedToInternet) }
        return removed.contains(id)
    }
    func delete(_ entry: RecordingDeletionEntry) throws {
        guard online else { throw URLError(.notConnectedToInternet) }
        removed.insert(entry.recordingID)
    }
    func upload(_ plan: CloudRecordingTransferPlan) { uploads += 1 }
    func uploadMetadata(_ envelope: CloudRecordingEnvelope) { uploads += 1 }
    func macRefinement(for id: UUID) -> CloudMacRefinement? { nil }
    func macSpeakerEdits(for id: UUID) -> CloudMacSpeakerEdits? { nil }
    func macTranscription(for id: UUID) -> CloudMacTranscription? { nil }
}

private actor DeletionDatabaseFixture: RecordingDeletionDatabase {
    private var records = [CKRecord.ID: CKRecord]()
    private var conflictOnce = false
    private var failRemoveOnce = false
    private var deleteDuringChildSave: UUID?
    func conflictOnNextSave() { conflictOnce = true }
    func failNextRemove() { failRemoveOnce = true }
    func raceDeletion(on id: UUID) { deleteDuringChildSave = id }
    func install(_ record: CKRecord) { records[record.recordID] = record.copy() as? CKRecord }
    func record(_ id: CKRecord.ID) throws -> CKRecord {
        guard let record = records[id] else { throw CKError(.unknownItem) }
        return record.copy() as! CKRecord
    }
    func saveUnchanged(_ record: CKRecord) throws {
        if conflictOnce { conflictOnce = false; throw CKError(.serverRecordChanged) }
        if records[record.recordID]?["deletedAt"] != nil, record["deletedAt"] == nil {
            throw CKError(.serverRecordChanged)
        }
        records[record.recordID] = record.copy() as? CKRecord
        if let id = deleteDuringChildSave {
            deleteDuringChildSave = nil
            let marker = CKRecord(recordType: "PrometheusRecording", recordID: CloudRecordingDeletionTransport.parentID(id))
            marker["deletedAt"] = Date() as NSDate
            records[marker.recordID] = marker
        }
    }
    func remove(_ id: CKRecord.ID) throws {
        if failRemoveOnce { failRemoveOnce = false; throw URLError(.notConnectedToInternet) }
        records.removeValue(forKey: id)
    }
    func has(_ id: CKRecord.ID) -> Bool { records[id] != nil }
}

struct RecordingDeletionTests {
    @Test @MainActor func confirmedUUIDSurvivesDismissalAndSelectionChangeBeforeTaskRuns() async throws {
        let container = try ModelContainer(for: Recording.self, AudioAsset.self, Transcript.self,
            TranscriptSegment.self, Speaker.self, MeetingAnalysis.self, AnalysisItem.self, ProcessingJob.self,
            ProcessingResult.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        let context = ModelContext(container)
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: true).appendingPathComponent("OriginalAudio")
        let first = Recording(title: "Confirmada", duration: 1, originalAudioPath: support.appendingPathComponent("missing-\(UUID()).m4a").path)
        let other = Recording(title: "Não confirmada", duration: 2, originalAudioPath: support.appendingPathComponent("missing-\(UUID()).m4a").path)
        context.insert(first); context.insert(other); try context.save()
        let firstID = first.id
        let otherID = other.id
        let root = root()
        defer { try? FileManager.default.removeItem(at: root) }
        let transport = DeletionPhoneTransport()
        await transport.setOnline()
        let sync = CloudRecordingSyncCoordinator(transport: transport, deletionJournal: RecordingDeletionJournal(root: root))
        var presentation: RecordingDeletionPresentation? = .confirmation(.init(id: firstID, title: first.title))
        let rendered = try #require(presentation)
        guard case let .confirmation(target) = rendered else { Issue.record("Alvo ausente"); return }
        // O alerta renderizado conserva este valor mesmo depois de SwiftUI
        // limpar seu Binding; nenhuma Task relê presentation/seleção mutável.
        let deletion = Task { try await sync.deleteRecording(id: target.id, in: context, enabled: true) }
        presentation = nil
        presentation = .confirmation(.init(id: otherID, title: other.title))
        try await deletion.value
        #expect(try context.fetch(FetchDescriptor<Recording>()).map(\.id) == [otherID])
        #expect(try await transport.isDeleted(firstID))
        #expect(try await !transport.isDeleted(otherID))
        #expect(presentation == .confirmation(.init(id: otherID, title: other.title)))
        // Repetir uma confirmação atrasada é seguro e não exclui o próximo item.
        try await sync.deleteRecording(id: firstID, in: context, enabled: true)
        #expect(try context.fetch(FetchDescriptor<Recording>()).map(\.id) == [otherID])
    }

    private func root() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("deletion-tests-\(UUID())", isDirectory: true)
    }
    private func entry(_ id: UUID = UUID()) -> RecordingDeletionEntry {
        RecordingDeletionEntry(recordingID: id, deletedAt: Date(timeIntervalSince1970: 1_000), artifactNames: ["audio.m4a"], localAudioPath: nil)
    }

    @Test func journalSurvivesRestartAndAcknowledgementNeverForgetsDeletion() async throws {
        let root = root()
        defer { try? FileManager.default.removeItem(at: root) }
        let item = entry()
        try await RecordingDeletionJournal(root: root).record(item)
        let reopened = RecordingDeletionJournal(root: root)
        #expect(try await reopened.entries() == [item])
        try await reopened.acknowledge(item.recordingID)
        #expect(try await reopened.contains(item.recordingID))
        #expect(try await reopened.entries().first?.cloudAcknowledged == true)
        try await reopened.record(item)
        #expect(try await reopened.entries().count == 1)
        #expect(try await reopened.entries().first?.cloudAcknowledged == true)
    }

    @Test func corruptJournalIsNotSilentlyReset() async throws {
        let root = root()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let id = UUID()
        let url = root.appendingPathComponent("\(id.uuidString.lowercased()).json")
        try Data("invalid".utf8).write(to: url)
        #expect(try await RecordingDeletionJournal(root: root).contains(id))
        await #expect(throws: (any Error).self) { try await RecordingDeletionJournal(root: root).entries() }
        #expect(try Data(contentsOf: url) == Data("invalid".utf8))
    }

    @Test @MainActor func offlineDeletionRetriesAfterRestartWithoutUploadingDeletedRecording() async throws {
        let container = try ModelContainer(for: Recording.self, AudioAsset.self, Transcript.self,
            TranscriptSegment.self, Speaker.self, MeetingAnalysis.self, AnalysisItem.self, ProcessingJob.self,
            ProcessingResult.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        let context = ModelContext(container)
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: true).appendingPathComponent("OriginalAudio", isDirectory: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let audio = support.appendingPathComponent("test-delete-\(UUID()).m4a")
        try Data([1, 2, 3]).write(to: audio)
        let parts = audio.appendingPathExtension("parts")
        try FileManager.default.createDirectory(at: parts, withIntermediateDirectories: true)
        try Data([4, 5, 6]).write(to: parts.appendingPathComponent("original-part.m4a"))
        defer { try? FileManager.default.removeItem(at: parts) }
        defer { try? FileManager.default.removeItem(at: audio) }
        let recording = Recording(title: "Sintética", duration: 3, originalAudioPath: audio.path)
        let unrelated = Recording(title: "Preservada", duration: 4, originalAudioPath: "/missing.m4a")
        context.insert(recording); context.insert(unrelated); try context.save()
        let id = recording.id
        let root = root()
        defer { try? FileManager.default.removeItem(at: root) }
        let transport = DeletionPhoneTransport()
        let journal = RecordingDeletionJournal(root: root)
        let coordinator = CloudRecordingSyncCoordinator(transport: transport, deletionJournal: journal)
        try await coordinator.deleteRecording(recording, in: context, enabled: true)
        #expect(!FileManager.default.fileExists(atPath: audio.path))
        #expect(!FileManager.default.fileExists(atPath: parts.path))
        #expect(try context.fetch(FetchDescriptor<Recording>()).map(\.id) == [unrelated.id])
        #expect(try await journal.entries().first?.cloudAcknowledged == false)
        #expect(coordinator.latestErrorMessage != nil)
        await transport.setOnline()
        let restarted = CloudRecordingSyncCoordinator(transport: transport,
            deletionJournal: RecordingDeletionJournal(root: root))
        await restarted.syncPending(recordings: [unrelated], in: context, enabled: true)
        #expect(try await journal.entries().first?.cloudAcknowledged == true)
        #expect(await transport.deleteCount() == 1)
        #expect(await transport.uploadCount() == 0)
        #expect(restarted.deletedRecordingIDs.contains(id))

        // Encerramento exatamente depois de persistir a intenção, antes de
        // apagar arquivo/SwiftData. Com sync desativado só a limpeza local roda.
        let interruptedAudio = support.appendingPathComponent("test-interrupted-delete-\(UUID()).m4a")
        try Data([4, 5, 6]).write(to: interruptedAudio)
        defer { try? FileManager.default.removeItem(at: interruptedAudio) }
        let interrupted = Recording(title: "Exclusão interrompida", duration: 3, originalAudioPath: interruptedAudio.path)
        context.insert(interrupted); try context.save()
        let interruptedID = interrupted.id
        try await journal.record(RecordingDeletionEntry(recordingID: interruptedID, deletedAt: .now,
            artifactNames: ["audio.m4a"], localAudioPath: RecordingFileManager.persistentPath(for: interruptedAudio)))
        let afterCrash = CloudRecordingSyncCoordinator(transport: transport,
            deletionJournal: RecordingDeletionJournal(root: root))
        await afterCrash.syncPending(recordings: [], in: context, enabled: false)
        #expect(!FileManager.default.fileExists(atPath: interruptedAudio.path))
        #expect(try context.fetch(FetchDescriptor<Recording>()).map(\.id) == [unrelated.id])
        #expect(await transport.deleteCount() == 1)
        #expect(try await journal.entries().first(where: { $0.recordingID == interruptedID })?.cloudAcknowledged == false)
        await afterCrash.syncPending(recordings: [], in: context, enabled: true)
        #expect(await transport.deleteCount() == 2)
        #expect(await transport.uploadCount() == 0)
    }

    @Test @MainActor func busyRecordingIsNotQueuedForDeletion() async throws {
        let root = root()
        defer { try? FileManager.default.removeItem(at: root) }
        let container = try ModelContainer(for: Recording.self, AudioAsset.self, Transcript.self,
            TranscriptSegment.self, Speaker.self, MeetingAnalysis.self, AnalysisItem.self, ProcessingJob.self,
            ProcessingResult.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        let recording = Recording(title: "Ativa", duration: 1, originalAudioPath: "/missing.m4a")
        container.mainContext.insert(recording)
        let journal = RecordingDeletionJournal(root: root)
        let sync = CloudRecordingSyncCoordinator(transport: DeletionPhoneTransport(), deletionJournal: journal, isProcessing: { _ in true })
        await #expect(throws: RecordingDeletionError.self) {
            try await sync.deleteRecording(recording, in: container.mainContext, enabled: true)
        }
        #expect(try await journal.entries().isEmpty)
    }

    @Test func cloudDeletionRetriesConflictsAndKeepsTerminalMarker() async throws {
        let item = entry()
        let database = DeletionDatabaseFixture()
        let transport = CloudRecordingDeletionTransport(store: database)
        let artifact = CKRecord(recordType: "PrometheusAudioArtifact",
            recordID: CloudRecordingDeletionTransport.artifactID(item.recordingID, name: "audio.m4a"))
        let unrelated = CKRecord(recordType: "PrometheusAudioArtifact",
            recordID: CloudRecordingDeletionTransport.artifactID(UUID(), name: "audio.m4a"))
        await database.install(artifact)
        await database.install(unrelated)
        await database.conflictOnNextSave()
        await database.failNextRemove()
        await #expect(throws: (any Error).self) { try await transport.delete(item) }
        #expect(try await transport.isDeleted(item.recordingID))
        try await transport.delete(item)
        #expect(!(await database.has(artifact.recordID)))
        #expect(await database.has(unrelated.recordID))
        #expect(await database.has(CloudRecordingDeletionTransport.parentID(item.recordingID)))
        await #expect(throws: RecordingDeletionError.self) { try await transport.requireLive(item.recordingID) }
        let old = CKRecord(recordType: "PrometheusRecording", recordID: CloudRecordingDeletionTransport.parentID(item.recordingID))
        await #expect(throws: (any Error).self) { try await transport.saveUnchanged(old) }
        #expect(try await transport.isDeleted(item.recordingID))
    }

    @Test func childUploadRacingWithDeletionIsRemoved() async throws {
        let id = UUID()
        let database = DeletionDatabaseFixture()
        let parent = CKRecord(recordType: "PrometheusRecording", recordID: CloudRecordingDeletionTransport.parentID(id))
        await database.install(parent)
        await database.raceDeletion(on: id)
        let transport = CloudRecordingDeletionTransport(store: database)
        let child = CKRecord(recordType: "PrometheusMacRefinement", recordID: CKRecord.ID(recordName: "refinement-\(id.uuidString.lowercased())"))
        await #expect(throws: RecordingDeletionError.self) { try await transport.saveChild(child, recordingID: id) }
        #expect(!(await database.has(child.recordID)))
        #expect(try await transport.isDeleted(id))
    }

    @Test func scopedRemovalRejectsRootAndSymlinksAndPreservesOtherRecordings() throws {
        let root = root()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let kept = root.appendingPathComponent("keep.m4a")
        let removed = root.appendingPathComponent("remove.m4a")
        let link = root.appendingPathComponent("link.m4a")
        try Data([1]).write(to: kept); try Data([2]).write(to: removed)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: kept)
        #expect(throws: RecordingDeletionError.self) { try RecordingDeletionFiles.remove(root, beneath: root) }
        #expect(throws: RecordingDeletionError.self) { try RecordingDeletionFiles.remove(link, beneath: root) }
        try RecordingDeletionFiles.remove(removed, beneath: root)
        try RecordingDeletionFiles.remove(removed, beneath: root)
        #expect(try Data(contentsOf: kept) == Data([1]))
    }
}
