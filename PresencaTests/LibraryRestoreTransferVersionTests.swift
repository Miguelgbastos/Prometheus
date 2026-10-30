import Foundation
import SwiftData
import Testing
@testable import Prometheus

@MainActor struct LibraryRestoreTransferVersionTests {
    @Test func selectedMacVersionKeepsItsOwnSpeakersAndOriginalTranscript() async throws {
        let helpers = LibraryRestoreTransferTests()
        let base = try helpers.fixture(parts: true); defer { base.remove() }
        let original = try JSONDecoder.prometheusCloudDecoder.decode(LibraryBackupDocument.self, from: base.offer.documentData)
        let source = try #require(original.transcripts.first)
        let macSpeaker = CloudSpeaker(id: UUID(), displayName: "Participante no resultado Mac", localLabel: "Voz refinada", manuallyAdjusted: true)
        let refined = CloudTranscript(id: UUID(), languageIdentifier: source.languageIdentifier, engine: "Fixture Mac", engineVersion: "1",
            text: source.text, segments: source.segments.map { .init(id: UUID(), startTime: $0.startTime, endTime: $0.endTime,
                text: $0.text, speakerID: macSpeaker.id, confidence: $0.confidence) })
        let version = CloudMacTranscription(schemaVersion: 3, recordingID: original.recordingID, sourceTranscriptID: source.id,
            sourceAudio: base.offer.manifest.audio, createdAt: Date(timeIntervalSince1970: 1_700_000_001), transcript: refined,
            analysis: .init(id: UUID(), summary: "Resumo refinado separado", items: []), speakers: [macSpeaker])
        var data = try #require(JSONSerialization.jsonObject(with: base.offer.documentData) as? [String: Any])
        data["macVersions"] = [try JSONSerialization.jsonObject(with: JSONEncoder.prometheusCloudEncoder.encode(version))]
        data["selectedTranscriptID"] = version.id.uuidString
        let document = try JSONDecoder.prometheusCloudDecoder.decode(LibraryBackupDocument.self, from: JSONSerialization.data(withJSONObject: data))
        let offer = try LibraryRestoreTransferPlanner.prepare(document: document, audio: base.offer.manifest.audio, files: base.offer.files)
        let received = try await LibraryRestoreTransferTests.Fixture(root: base.root, offer: offer).receive()
        let owner = try helpers.container(), context = owner.mainContext
        #expect(try await PhoneLibraryRestoreTransfer.adopt(received, in: context, support: base.support, captureIsActive: { false }) == 1)
        let recording = try #require(context.fetch(FetchDescriptor<Recording>()).first)
        #expect(recording.transcripts.count == 1 && recording.transcripts[0].id == source.id)
        #expect(recording.speakers[0].id == original.speakers[0].id && recording.speakers[0].displayName == "Ana")
        let result = try #require(recording.processingJobs.flatMap(\.results).first(where: { $0.id == version.id }))
        #expect(result.macTranscription == version)
        #expect(result.macTranscription?.transcript.segments[0].speakerID == macSpeaker.id)
        #expect(result.macTranscription?.speakers?[0].displayName == macSpeaker.displayName)
        #expect(MeetingVersionSelection.resolve(recording).macVersion?.id == version.id)
        #expect(recording.processingJobs.flatMap(\.results).count == original.results.count + 1)
    }
}
