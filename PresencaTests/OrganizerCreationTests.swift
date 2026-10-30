import CloudKit
import Foundation
import Testing
@testable import Prometheus

struct OrganizerCreationTests {
    private func key(_ recordingID: UUID, title: String = "Enviar proposta") -> String {
        MeetingOrganizerIdentity.key(recordingID: recordingID, intent: .task,
            quote: "Ana deve enviar proposta e atualizar contrato amanhã.", title: title,
            sourceTimestamp: 10, assignee: "Ana", dateText: "amanhã", startTimeText: nil, endTimeText: nil, location: nil)
    }

    @Test func identityDoesNotCollapseDifferentTasksFromOneSentence() {
        let id = UUID()
        #expect(key(id) != key(id, title: "Atualizar contrato"))
        #expect(key(id) == key(id, title: " ENVIAR  PROPOSTA "))
    }

    @Test func oneCloudReservationWinsAcrossTwoDevices() async throws {
        let id = UUID(), db = MetadataTestDatabase()
        try await db.install(MetadataTestFixture.parent(id))
        let phone = CloudOrganizerCreationStore(store: db), mac = CloudOrganizerCreationStore(store: db)
        let claim = try await phone.reserve(recordingID: id, keys: [key(id)])
        do { _ = try await mac.reserve(recordingID: id, keys: [key(id)]); Issue.record("Segunda reserva foi aceita") }
        catch MeetingOrganizerCreationError.alreadyHandled { }
        try await phone.finish(claim, outcome: .created)
        try await phone.finish(claim, outcome: .created) // ACK repetido é idempotente.
        do { try await phone.finish(claim, outcome: .cancelled); Issue.record("Recibo criado foi removido") }
        catch MeetingOrganizerCreationError.alreadyHandled { }
        do { _ = try await mac.reserve(recordingID: id, keys: [key(id)]); Issue.record("Recibo terminal liberou duplicação") }
        catch MeetingOrganizerCreationError.alreadyHandled { }
    }

    @Test func cleanCancellationCanReleaseButUncertainCommitCannot() async throws {
        let id = UUID(), db = MetadataTestDatabase()
        try await db.install(MetadataTestFixture.parent(id))
        let store = CloudOrganizerCreationStore(store: db)
        let clean = try await store.reserve(recordingID: id, keys: [key(id)])
        try await store.finish(clean, outcome: .cancelled)
        let uncertain = try await store.reserve(recordingID: id, keys: [key(id)])
        try await store.finish(uncertain, outcome: .uncertain)
        do { try await store.finish(uncertain, outcome: .cancelled); Issue.record("Reserva incerta foi apagada") }
        catch MeetingOrganizerCreationError.alreadyHandled { }
    }

    @Test func racingCloudClientsHaveExactlyOneReservationWinner() async throws {
        let id = UUID(), db = MetadataTestDatabase()
        try await db.install(MetadataTestFixture.parent(id))
        let first = CloudOrganizerCreationStore(store: db), second = CloudOrganizerCreationStore(store: db)
        let receiptKey = key(id)
        let winners = await withTaskGroup(of: Bool.self, returning: Int.self) { group in
            group.addTask { (try? await first.reserve(recordingID: id, keys: [receiptKey])) != nil }
            group.addTask { (try? await second.reserve(recordingID: id, keys: [receiptKey])) != nil }
            var count = 0
            for await won in group where won { count += 1 }
            return count
        }
        #expect(winners == 1)
    }

    @Test func lostCloudAcknowledgementNeverPermitsBlindRetry() async throws {
        let id = UUID(), db = MetadataTestDatabase()
        try await db.install(MetadataTestFixture.parent(id))
        let store = CloudOrganizerCreationStore(store: db)
        await db.loseNextAcknowledgement()
        do { _ = try await store.reserve(recordingID: id, keys: [key(id)]); Issue.record("ACK perdido não foi simulado") }
        catch is URLError { }
        do { _ = try await store.reserve(recordingID: id, keys: [key(id)]); Issue.record("Reserva ambígua foi repetida") }
        catch MeetingOrganizerCreationError.alreadyHandled { }
    }

    @Test func deletionWinsAndDoesNotRecreateParent() async throws {
        let id = UUID(), db = MetadataTestDatabase()
        try await db.install(MetadataTestFixture.parent(id))
        await db.deleteDuringNextSave()
        let store = CloudOrganizerCreationStore(store: db)
        do { _ = try await store.reserve(recordingID: id, keys: [key(id)]); Issue.record("Reunião excluída foi reservada") }
        catch RecordingDeletionError.deleted { }
        let parent = try await db.record(CloudRecordingDeletionTransport.parentID(id))
        #expect(parent["deletedAt"] != nil && parent["organizerReceipts"] == nil)
    }

    @Test @MainActor func phoneMergesOtherWindowsReceiptsAfterAwait() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("organizer-merge-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID(), first = AppleOrganizerService(root: root), second = AppleOrganizerService(root: root)
        let firstKey = key(id), otherKey = key(id, title: "Atualizar contrato")
        var writes = 0
        let cloud = FixtureOrganizerCloud {
            try await second.performCreation(recordingID: id, keys: [otherKey], coordination: nil,
                sourceIsCurrent: { true }, write: { writes += 1 })
        }
        try await first.performCreation(recordingID: id, keys: [firstKey], coordination: cloud,
            sourceIsCurrent: { true }, write: { writes += 1 })
        let reopened = AppleOrganizerService(root: root)
        #expect(writes == 2 && reopened.wasHandled(firstKey) && reopened.wasHandled(otherKey))
    }

    @Test @MainActor func sourceChangedDuringReservationNeverWrites() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("organizer-stale-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID(), service = AppleOrganizerService(root: root)
        var current = true, writes = 0
        let cloud = FixtureOrganizerCloud { current = false }
        do {
            try await service.performCreation(recordingID: id, keys: [key(id)], coordination: cloud,
                sourceIsCurrent: { current }, write: { writes += 1 })
            Issue.record("Origem obsoleta foi aceita")
        } catch MeetingOrganizerCreationError.changed { }
        #expect(writes == 0 && !service.wasHandled(key(id)))
        #expect(await cloud.outcomes == [.cancelled])
    }

    @Test @MainActor func ambiguousExternalWriteIsNotRepeated() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("organizer-uncertain-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID(), service = AppleOrganizerService(root: root)
        var writes = 0
        do {
            try await service.performCreation(recordingID: id, keys: [key(id)], coordination: nil,
                sourceIsCurrent: { true }, write: { writes += 1; throw URLError(.unknown) })
        } catch is URLError { }
        let reopened = AppleOrganizerService(root: root)
        do {
            try await reopened.performCreation(recordingID: id, keys: [key(id)], coordination: nil,
                sourceIsCurrent: { true }, write: { writes += 1 })
            Issue.record("Escrita ambígua repetiu")
        } catch MeetingOrganizerCreationError.alreadyHandled { }
        #expect(writes == 1)
    }
}

private actor FixtureOrganizerCloud: MeetingOrganizerCloudCoordinating {
    let onReserve: @MainActor @Sendable () async throws -> Void
    private(set) var outcomes: [MeetingOrganizerCreationOutcome] = []
    init(_ onReserve: @escaping @MainActor @Sendable () async throws -> Void) { self.onReserve = onReserve }
    func reserve(recordingID: UUID, keys: [String]) async throws -> MeetingOrganizerCreationClaim {
        try await onReserve()
        return .init(recordingID: recordingID, token: UUID(), keys: keys)
    }
    func finish(_ claim: MeetingOrganizerCreationClaim, outcome: MeetingOrganizerCreationOutcome) async throws { outcomes.append(outcome) }
}
