import Foundation
import SwiftData
import Testing
@testable import Prometheus

private actor PublicationPhoneTransport: PhoneCloudRecordingTransport {
    private var published = false
    private var offline = false
    private(set) var audioUploads = 0
    private(set) var metadataUploads = 0
    func setOffline(_ value: Bool) { offline = value }
    func isAudioPublished(_ envelope: CloudRecordingEnvelope) async throws -> Bool {
        if offline { throw URLError(.notConnectedToInternet) }; return published
    }
    func upload(_ plan: CloudRecordingTransferPlan) async throws { audioUploads += 1; published = true }
    func uploadMetadata(_ envelope: CloudRecordingEnvelope) async throws { metadataUploads += 1 }
    func macRefinement(for id: UUID) async throws -> CloudMacRefinement? { nil }
    func macSpeakerEdits(for id: UUID) async throws -> CloudMacSpeakerEdits? { nil }
    func macTranscription(for id: UUID) async throws -> CloudMacTranscription? { nil }
    func isDeleted(_ id: UUID) async throws -> Bool { false }
    func delete(_ entry: RecordingDeletionEntry) async throws {}
}

@MainActor struct CloudPublicationSyncTests {
    private func container() throws -> ModelContainer {
        try ModelContainer(for: Recording.self, AudioAsset.self, Transcript.self, TranscriptSegment.self,
            Speaker.self, MeetingAnalysis.self, AnalysisItem.self, ProcessingJob.self, ProcessingResult.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
    }
    @Test func legacySyncedFlagDoesNotSkipAudioInNewEnvironment() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("publication-phone-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("audio.m4a"), bytes = Data("synthetic original".utf8)
        try bytes.write(to: url)
        let owner = try container(), context = owner.mainContext
        let recording = Recording(title: "Migração", duration: 5, originalAudioPath: url.path)
        recording.audioAsset = AudioAsset(relativeFilePath: url.path, fileSize: Int64(bytes.count), duration: 5,
            checksum: RecordingFileManager.checksum(of: url))
        recording.audioAsset?.cloudStatusRaw = CloudRecordingSyncState.synced.rawValue
        context.insert(recording); try context.save()
        let cloud = PublicationPhoneTransport()
        let sync = CloudRecordingSyncCoordinator(transport: cloud,
            deletionJournal: RecordingDeletionJournal(root: root.appendingPathComponent("deletions")))
        await sync.syncIfNeeded(recording: recording, in: context, enabled: true)
        #expect(await cloud.audioUploads == 1)
        #expect(recording.audioAsset?.cloudStatusRaw == CloudRecordingSyncState.synced.rawValue)
        await sync.syncIfNeeded(recording: recording, in: context, enabled: true)
        #expect(await cloud.audioUploads == 1)
        #expect(await cloud.metadataUploads == 1)
        #expect(try Data(contentsOf: url) == bytes)
        #expect(sync.latestErrorMessage == nil)
        await cloud.setOffline(true)
        await sync.syncIfNeeded(recording: recording, in: context, enabled: true)
        #expect(recording.audioAsset?.cloudStatusRaw == CloudRecordingSyncState.needsAttention.rawValue)
        #expect(await cloud.audioUploads == 1)
        #expect(try Data(contentsOf: url) == bytes)
        await cloud.setOffline(false)
        await sync.syncIfNeeded(recording: recording, in: context, enabled: true)
        #expect(await cloud.audioUploads == 1)
        #expect(recording.audioAsset?.cloudStatusRaw == CloudRecordingSyncState.synced.rawValue)
    }
}
