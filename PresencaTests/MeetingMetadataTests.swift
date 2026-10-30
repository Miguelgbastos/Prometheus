import CloudKit
import Foundation
import SwiftData
import Testing
@testable import Prometheus

private actor MetadataPhoneTransport: PhoneCloudRecordingTransport {
    let store: CloudMeetingMetadataStore
    private var hold = false
    private var response: CheckedContinuation<Void, Never>?
    private var waiting: CheckedContinuation<Void, Never>?
    private var calls = 0
    init(_ database: MetadataTestDatabase) { store = CloudMeetingMetadataStore(store: database) }
    func holdResponse() { hold = true }
    func count() -> Int { calls }
    func waitForResponse() async {
        if response != nil { return }
        await withCheckedContinuation { waiting = $0 }
    }
    func release() { response?.resume(); response = nil; hold = false }
    func exchangeMeetingMetadata(_ id: UUID, local: MeetingMetadataValues, state: MeetingMetadataState?) async throws -> MeetingMetadataExchange? {
        calls += 1
        let result = try await store.exchange(recordingID: id, local: local, state: state)
        if hold { await withCheckedContinuation { response = $0; waiting?.resume(); waiting = nil } }
        return result
    }
    func upload(_ plan: CloudRecordingTransferPlan) {}
    func uploadMetadata(_ envelope: CloudRecordingEnvelope) {}
    func isDeleted(_ id: UUID) -> Bool { false }
    func delete(_ entry: RecordingDeletionEntry) {}
    func macRefinement(for id: UUID) -> CloudMacRefinement? { nil }
    func macSpeakerEdits(for id: UUID) -> CloudMacSpeakerEdits? { nil }
    func macTranscription(for id: UUID) -> CloudMacTranscription? { nil }
}

struct MeetingMetadataTests {
    @Test func bootstrapAndIndependentEditsNeverTouchOriginalPayload() async throws {
        let id = UUID(), db = MetadataTestDatabase(), base = MetadataTestFixture.original
        let parent = try MetadataTestFixture.parent(id)
        await db.install(parent)
        let store = CloudMeetingMetadataStore(store: db)
        let first = try #require(await store.exchange(recordingID: id, local: base, state: nil))
        var phone = base; phone.title = "Título do iPhone"
        let sent = try #require(await store.exchange(recordingID: id, local: phone, state: first.state))
        var mac = base; mac.notes = "Notas do Mac"
        let merged = try #require(await store.exchange(recordingID: id, local: mac, state: first.state))
        #expect(merged.local.title == phone.title && merged.local.notes == mac.notes && merged.state.conflicts.isEmpty)
        let received = try #require(await store.exchange(recordingID: id, local: sent.local, state: sent.state))
        #expect(received.local == merged.local)
        let final = try await db.record(parent.recordID)
        #expect(final["envelope"] as? Data == parent["envelope"] as? Data)
        #expect(final["unchangedAudio"] as? Data == Data([1, 2, 3]))
    }

    @Test func sameFieldConflictPersistsAndExplicitChoiceDoesNotAuthorizeLaterEdit() async throws {
        let id = UUID(), db = MetadataTestDatabase(), base = MetadataTestFixture.original
        await db.install(try MetadataTestFixture.parent(id))
        let store = CloudMeetingMetadataStore(store: db)
        let initial = try #require(await store.exchange(recordingID: id, local: base, state: nil))
        var phone = base; phone.title = "iPhone"
        let phoneSaved = try #require(await store.exchange(recordingID: id, local: phone, state: initial.state))
        var mac = base; mac.title = "Mac"
        var conflict = try #require(await store.exchange(recordingID: id, local: mac, state: initial.state))
        #expect(conflict.local == mac && conflict.state.conflicts["title"]?.remoteValue == "iPhone")
        conflict.state = try JSONDecoder().decode(MeetingMetadataState.self, from: JSONEncoder().encode(conflict.state))
        conflict.state.resolve(.title, keepLocal: true, local: &conflict.local)
        phone.title = "iPhone mais recente"
        _ = try await store.exchange(recordingID: id, local: phone, state: phoneSaved.state)
        var newer = try #require(await store.exchange(recordingID: id, local: conflict.local, state: conflict.state))
        #expect(newer.local.title == "Mac" && newer.state.conflicts["title"]?.remoteValue == phone.title)
        newer.state.resolve(.title, keepLocal: false, local: &newer.local)
        let final = try #require(await store.exchange(recordingID: id, local: newer.local, state: newer.state))
        #expect(final.local == phone && final.state.conflicts.isEmpty)
    }

    @Test func compareAndSwapRetriesWithNewRemoteInsteadOfOverwritingIt() async throws {
        let id = UUID(), db = MetadataTestDatabase(), base = MetadataTestFixture.original
        await db.install(try MetadataTestFixture.parent(id))
        let store = CloudMeetingMetadataStore(store: db)
        let initial = try #require(await store.exchange(recordingID: id, local: base, state: nil))
        let parent = try await db.record(CloudRecordingDeletionTransport.parentID(id))
        var raced = try JSONDecoder().decode(MeetingMetadataDocument.self, from: parent["meetingMetadata"] as! Data)
        raced.values.title = "Remoto concorrente"; raced.titleVersion = UUID()
        await db.race(raced)
        var edited = base; edited.title = "Local concorrente"
        let result = try #require(await store.exchange(recordingID: id, local: edited, state: initial.state))
        #expect(result.local == edited && result.state.conflicts["title"]?.remoteValue == raced.values.title)
        #expect(await db.saveCount() == 2) // bootstrap + tentativa rejeitada
    }

    @Test func missingParentAndTerminalDeletionCannotBeRevived() async throws {
        let id = UUID(), db = MetadataTestDatabase(), base = MetadataTestFixture.original
        let store = CloudMeetingMetadataStore(store: db)
        #expect(try await store.exchange(recordingID: id, local: base, state: nil) == nil)
        #expect(await db.saveCount() == 0)
        await db.install(try MetadataTestFixture.parent(id))
        await db.deleteDuringNextSave()
        await #expect(throws: RecordingDeletionError.self) { try await store.exchange(recordingID: id, local: base, state: nil) }
        let tombstone = try await db.record(CloudRecordingDeletionTransport.parentID(id))
        #expect(tombstone["deletedAt"] != nil && tombstone["meetingMetadata"] == nil && tombstone["envelope"] == nil)
    }

    @Test func ambiguousSaveConvergesAndFuturePayloadFailsClosed() async throws {
        let id = UUID(), db = MetadataTestDatabase(), base = MetadataTestFixture.original
        await db.install(try MetadataTestFixture.parent(id))
        let store = CloudMeetingMetadataStore(store: db)
        await db.loseNextAcknowledgement()
        await #expect(throws: URLError.self) { try await store.exchange(recordingID: id, local: base, state: nil) }
        let result = try #require(await store.exchange(recordingID: id, local: base, state: nil))
        #expect(result.state.isValid && result.state.conflicts.isEmpty)
        #expect(await db.saveCount() == 1)
        let record = try await db.record(CloudRecordingDeletionTransport.parentID(id))
        var remote = try JSONDecoder().decode(MeetingMetadataDocument.self, from: record["meetingMetadata"] as! Data)
        remote.schemaVersion = 2
        record["meetingMetadata"] = try JSONEncoder().encode(remote) as NSData
        await db.install(record)
        await #expect(throws: MeetingMetadataError.self) { try await store.exchange(recordingID: id, local: base, state: result.state) }
        #expect(await db.saveCount() == 1)
    }

    @Test @MainActor func phonePersistsReceivedMetadataWithoutChangingAudioOrResults() async throws {
        let context = try context(), recording = Recording(title: MetadataTestFixture.original.title, duration: 12, originalAudioPath: "OriginalAudio/unchanged.m4a")
        recording.notes = MetadataTestFixture.original.notes
        recording.activeResultID = UUID()
        let activeResult = recording.activeResultID
        context.insert(recording); try context.save()
        let id = recording.id, db = MetadataTestDatabase()
        await db.install(try MetadataTestFixture.parent(id))
        let transport = MetadataPhoneTransport(db)
        let coordinator = CloudRecordingSyncCoordinator(transport: transport)
        #expect(try await coordinator.syncMeetingMetadata(recording, in: context))
        let before = try JSONDecoder().decode(MeetingMetadataState.self, from: #require(recording.cloudMetadataStateData))
        var edited = before.baseline; edited.title = "Editado no Mac"; edited.notes = "Notas vindas do Mac"
        _ = try await transport.store.exchange(recordingID: id, local: edited, state: before)
        #expect(try await coordinator.syncMeetingMetadata(recording, in: context))
        let reloaded = try #require(ModelContext(context.container).fetch(FetchDescriptor<Recording>()).first)
        #expect(reloaded.title == edited.title && reloaded.notes == edited.notes && reloaded.cloudMetadataStateData != nil)
        #expect(recording.originalAudioPath == "OriginalAudio/unchanged.m4a" && recording.activeResultID == activeResult && recording.transcripts.isEmpty)
    }

    @Test @MainActor func typingDuringPhoneResponseRemainsLocalAndDeletedModelIsNotReinserted() async throws {
        let context = try context(), recording = Recording(title: MetadataTestFixture.original.title, duration: 12, originalAudioPath: "fixture.m4a")
        recording.notes = MetadataTestFixture.original.notes
        context.insert(recording); try context.save()
        let db = MetadataTestDatabase(); await db.install(try MetadataTestFixture.parent(recording.id))
        let transport = MetadataPhoneTransport(db), coordinator = CloudRecordingSyncCoordinator(transport: MetadataPhoneTransport(db))
        #expect(try await coordinator.syncMeetingMetadata(recording, in: context))
        let state = try JSONDecoder().decode(MeetingMetadataState.self, from: #require(recording.cloudMetadataStateData))
        var remote = state.baseline; remote.notes = "Notas remotas"
        _ = try await transport.store.exchange(recordingID: recording.id, local: remote, state: state)
        let pendingCoordinator = CloudRecordingSyncCoordinator(transport: transport)
        await transport.holdResponse()
        let pending = Task { try await pendingCoordinator.syncMeetingMetadata(recording, in: context) }
        await transport.waitForResponse()
        recording.notes = "Digitação mais recente"; try context.save()
        await transport.release(); _ = try await pending.value
        #expect(recording.notes == "Digitação mais recente")
        #expect(try JSONDecoder().decode(MeetingMetadataState.self, from: #require(recording.cloudMetadataStateData)).baseline.notes == remote.notes)
        await transport.holdResponse()
        let deleting = Task { try await pendingCoordinator.syncMeetingMetadata(recording, in: context) }
        await transport.waitForResponse(); context.delete(recording); try context.save()
        await transport.release(); _ = try await deleting.value
        #expect(try context.fetchCount(FetchDescriptor<Recording>()) == 0)
    }

    @Test @MainActor func invalidStateAndStaleConflictChoiceDoNotDiscardLocalText() async throws {
        let context = try context(), recording = Recording(title: "Local", duration: 1, originalAudioPath: "fixture.m4a")
        context.insert(recording); try context.save()
        let transport = MetadataPhoneTransport(MetadataTestDatabase()), coordinator = CloudRecordingSyncCoordinator(transport: transport)
        recording.cloudMetadataStateData = Data("invalid".utf8)
        await #expect(throws: (any Error).self) { try await coordinator.syncMeetingMetadata(recording, in: context) }
        #expect(await transport.count() == 0 && recording.title == "Local")
        var state = MeetingMetadataState(baseline: MetadataTestFixture.original)
        let token = UUID(); state.conflicts["title"] = .init(remoteValue: "Remoto", remoteVersion: token)
        recording.cloudMetadataStateData = try JSONEncoder().encode(state); try context.save()
        #expect(throws: MeetingMetadataError.self) {
            try coordinator.resolveMeetingMetadata(.title, keepLocal: false, expectedRemoteVersion: UUID(), recording: recording, in: context)
        }
        #expect(recording.title == "Local")
        try coordinator.resolveMeetingMetadata(.title, keepLocal: false, expectedRemoteVersion: token, recording: recording, in: context)
        #expect(recording.title == "Remoto")
    }

    @MainActor private func context() throws -> ModelContext {
        let container = try ModelContainer(for: Recording.self, AudioAsset.self, Transcript.self, TranscriptSegment.self,
            Speaker.self, MeetingAnalysis.self, AnalysisItem.self, ProcessingJob.self, ProcessingResult.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        return ModelContext(container)
    }
}
