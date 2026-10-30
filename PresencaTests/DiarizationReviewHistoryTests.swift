import Foundation
import Testing
@testable import Prometheus

struct DiarizationReviewHistoryTests {
    @Test func historyKeepsNamesAndAssignmentsWithoutOverwriteAndIsRemovedWithRecording() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("PrometheusReviewHistory-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let speakerID = UUID()
        let snapshot = DiarizationReviewSnapshot(id: UUID(), recordingID: UUID(), transcriptID: UUID(), createdAt: Date(timeIntervalSince1970: 0),
            previousAlgorithmVersion: 4, speakers: [.init(id: speakerID, displayName: "Pessoa sintética", localLabel: "Voz 1", manuallyAdjusted: true)],
            assignments: [.init(segmentID: UUID(), speakerID: speakerID, startTime: 1, endTime: 3)])
        let url = try DiarizationReviewHistory.persist(snapshot, directory: directory)
        let before = try Data(contentsOf: url)
        #expect(try JSONDecoder().decode(DiarizationReviewSnapshot.self, from: before) == snapshot)
        #expect(throws: (any Error).self) { try DiarizationReviewHistory.persist(snapshot, directory: directory) }
        #expect(try Data(contentsOf: url) == before)
        let names = try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)
        #expect(names == [url.lastPathComponent])
        try DiarizationReviewHistory.remove(recordingID: snapshot.recordingID, directory: directory)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func snapshotFailureIsThrownBeforeCallerCanReplaceItsCurrentAssignments() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("PrometheusReviewFailure-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let blocked = directory.appendingPathComponent("not-a-directory")
        try Data("synthetic".utf8).write(to: blocked)
        let original = UUID()
        var current = original
        let snapshot = DiarizationReviewSnapshot(id: UUID(), recordingID: UUID(), transcriptID: UUID(), createdAt: .now,
            previousAlgorithmVersion: 4, speakers: [], assignments: [])
        do {
            _ = try DiarizationReviewHistory.persist(snapshot, directory: blocked)
            current = UUID()
            Issue.record("A substituição deve abortar se o histórico não pôde ser salvo")
        } catch { }
        #expect(current == original)
    }
}
