import Foundation
import SwiftData
import Testing
@testable import Prometheus

private actor RestoredTransportFixture: PhoneCloudRecordingTransport {
    let envelope: CloudRecordingEnvelope
    let offer: LibraryRestoreTransferOffer
    var deleted = false, failDocument = false, deleteDuringDownload = false
    private(set) var downloads = 0, uploads = 0
    init(envelope: CloudRecordingEnvelope, offer: LibraryRestoreTransferOffer) { self.envelope = envelope; self.offer = offer }
    func fail(_ value: Bool) { failDocument = value }
    func deleteOnDownload() { deleteDuringDownload = true }
    func incomingMacRecordings() -> [CloudRecordingEnvelope] { [envelope] }
    func downloadRestoredArtifact(_ artifact: CloudAudioArtifact, envelope: CloudRecordingEnvelope, to target: URL) throws {
        downloads += 1
        if deleteDuringDownload { deleted = true }
        if artifact.remoteName == offer.manifest.document.remoteName {
            if failDocument { throw URLError(.notConnectedToInternet) }
            try offer.documentData.write(to: target, options: .withoutOverwriting)
        } else {
            guard let file = offer.files.first(where: { $0.artifact == artifact }) else { throw LibraryRestoreTransferError.integrity }
            try FileManager.default.copyItem(at: file.source, to: target)
        }
    }
    func isDeleted(_ id: UUID) -> Bool { deleted }
    func delete(_ entry: RecordingDeletionEntry) { deleted = true }
    func upload(_ plan: CloudRecordingTransferPlan) { uploads += 1 }
    func uploadMetadata(_ envelope: CloudRecordingEnvelope) { uploads += 1 }
    func macRefinement(for id: UUID) -> CloudMacRefinement? { nil }
    func macSpeakerEdits(for id: UUID) -> CloudMacSpeakerEdits? { nil }
    func macTranscription(for id: UUID) -> CloudMacTranscription? { nil }
}

@MainActor struct RestoredCloudIntegrationTests {
    private func setup(_ fixture: LibraryRestoreTransferTests.Fixture) throws -> (CloudRecordingEnvelope, RestoredTransportFixture, CloudRecordingSyncCoordinator) {
        let doc = try JSONDecoder.prometheusCloudDecoder.decode(LibraryBackupDocument.self, from: fixture.offer.documentData)
        let record = Recording(title: doc.title, createdAt: doc.createdAt, duration: doc.duration, originalAudioPath: "", captureSessionID: doc.recordingID)
        record.id = doc.recordingID
        let base = CloudRecordingEnvelope(recording: record, audio: fixture.offer.manifest.audio)
        let envelope = try base.transferEnvelope(fixture.offer.manifest)
        let transport = RestoredTransportFixture(envelope: envelope, offer: fixture.offer)
        let sync = CloudRecordingSyncCoordinator(transport: transport,
            deletionJournal: RecordingDeletionJournal(root: fixture.root.appendingPathComponent("deletions")), restoredSupport: fixture.support)
        return (envelope, transport, sync)
    }
    @Test func automaticPollReceivesHistoryOnceWithoutEchoOrInference() async throws {
        let helpers = LibraryRestoreTransferTests(), fixture = try helpers.fixture(parts: true); defer { fixture.remove() }
        let (envelope, transport, sync) = try setup(fixture)
        #expect(envelope.schemaVersion == 4 && !envelope.isValidMacCapture && envelope.restoredTransferManifest != nil)
        #expect(envelope.restoredArtifactNames.contains("restored-backup.json"))
        let owner = try helpers.container(), context = owner.mainContext
        await sync.syncPending(recordings: [], in: context, enabled: false)
        #expect(await transport.downloads == 0)
        await sync.syncPending(recordings: [], in: context, enabled: true)
        let record = try #require(context.fetch(FetchDescriptor<Recording>()).first)
        #expect(record.macOriginEnvelope?.restoredTransferManifest == fixture.offer.manifest)
        #expect(record.transcripts.count == 1 && record.analyses.count == 1 && record.speakers[0].displayName == "Ana")
        #expect(record.processingJobs[0].pipelineVersion == TranscriptionPipelineVersion.restoredLibrary)
        #expect(record.hasOriginalAudio)
        let count = await transport.downloads
        #expect(count == fixture.offer.manifest.artifacts.count)
        record.notes = "Alteração local"; try context.save()
        await sync.syncPending(recordings: [], in: context, enabled: true)
        #expect(await transport.downloads == count)
        #expect(await transport.uploads == 0)
        #expect(record.notes == "Alteração local")
        #expect(sync.latestErrorMessage == nil)
    }
    @Test func interruptedDownloadRetriesWithoutPublishingPartialHistory() async throws {
        let helpers = LibraryRestoreTransferTests(), fixture = try helpers.fixture(); defer { fixture.remove() }
        let (_, transport, sync) = try setup(fixture), owner = try helpers.container()
        await transport.fail(true)
        await sync.syncPending(recordings: [], in: owner.mainContext, enabled: true)
        #expect(try owner.mainContext.fetchCount(FetchDescriptor<Recording>()) == 0)
        #expect(sync.latestErrorMessage != nil)
        await transport.fail(false)
        await sync.syncPending(recordings: [], in: owner.mainContext, enabled: true)
        #expect(try owner.mainContext.fetchCount(FetchDescriptor<Recording>()) == 1)
        #expect(sync.latestErrorMessage == nil)
    }
    @Test func remoteDeletionDuringDownloadDoesNotResurrectMeeting() async throws {
        let helpers = LibraryRestoreTransferTests(), fixture = try helpers.fixture(); defer { fixture.remove() }
        let (_, transport, sync) = try setup(fixture), owner = try helpers.container()
        await transport.deleteOnDownload()
        await sync.syncPending(recordings: [], in: owner.mainContext, enabled: true)
        #expect(try owner.mainContext.fetchCount(FetchDescriptor<Recording>()) == 0)
        #expect(sync.deletedRecordingIDs.contains(fixture.offer.manifest.recordingID))
    }
}
