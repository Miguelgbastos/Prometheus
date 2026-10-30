import CoreMedia
import Foundation
import Speech
import CryptoKit

// The adapter only needs this error case; no inference/prompt/UI is loaded.
nonisolated enum MacTranscriptionError: Error { case audioUnavailable }

@main struct AcousticAlignmentChecks {
    static func main() throws {
        let first = UUID(), second = UUID()
        let raw: [DiarizationSegmentDraft] = [
            .init(speakerID: first, startTime: 0, endTime: 3, confidence: 1),
            .init(speakerID: second, startTime: 3, endTime: 3.4, confidence: 1),
            .init(speakerID: first, startTime: 3.4, endTime: 6, confidence: 1)
        ]
        precondition(DiarizationPostProcessor.smoothAndMerge(raw).map(\.speakerID) == [first, second, first])
        precondition(SpeakerTurnAligner.speakerID(start: 0, end: 6, turns: raw) == first)
        precondition(SpeakerTurnAligner.speakerID(start: 2, end: 4, turns: raw) == nil)
        precondition(SpeakerTurnAligner.speakerID(start: 3, end: 3.4, turns: raw) == second)
        let overlapped: [DiarizationSegmentDraft] = [
            .init(speakerID: first, startTime: 0, endTime: 5, confidence: 1),
            .init(speakerID: second, startTime: 1, endTime: 4, confidence: 1)
        ]
        precondition(SpeakerTurnAligner.speakerID(start: 0, end: 5, turns: overlapped) == nil)
        precondition(SpeakerTurnAligner.speakerID(start: 0, end: 5, turns: Array(repeating: raw[1], count: 10)) == nil)
        precondition(SpeakerTurnAligner.uncoveredDuration(start: 0, end: 10, excluding: [(2, 5), (3, 7)]) == 5)

        var hello = AttributedString("Olá")
        hello.audioTimeRange = CMTimeRange(start: CMTime(seconds: 1, preferredTimescale: 600),
            duration: CMTime(seconds: 0.5, preferredTimescale: 600))
        var name = AttributedString("Maria")
        name.audioTimeRange = CMTimeRange(start: CMTime(seconds: 3, preferredTimescale: 600),
            duration: CMTime(seconds: 1, preferredTimescale: 600))
        let range = CMTimeRange(start: .zero, duration: CMTime(seconds: 8, preferredTimescale: 600))
        let parts = SpeechTimedTextSegmentation.segments(from: hello + AttributedString(" ") + name + AttributedString("."), fallbackRange: range)
        precondition(parts.map(\.text) == ["Olá", "Maria."])
        precondition(parts.map(\.startTime) == [1, 3] && parts.map(\.endTime) == [1.5, 4])
        let untimed = SpeechTimedTextSegmentation.segments(from: AttributedString("Sem intervalos individuais"), fallbackRange: range)
        precondition(untimed.count == 1 && untimed[0].startTime == 0 && untimed[0].endTime == 8)
        let mixedTiming = SpeechTimedTextSegmentation.segments(from: hello + AttributedString(" pessoa ") + name, fallbackRange: range)
        precondition(mixedTiming.count == 1 && mixedTiming[0].text == "Olá pessoa Maria")
        precondition(mixedTiming[0].startTime == 0 && mixedTiming[0].endTime == 8)
        let shortRange = CMTimeRange(start: .zero, duration: CMTime(seconds: 1, preferredTimescale: 1_000))
        for bounds in [(1.001, 1.005), (-0.005, -0.001), (1.02, 1.04)] {
            var outside = AttributedString("conteúdo preservado")
            outside.audioTimeRange = CMTimeRange(start: CMTime(seconds: bounds.0, preferredTimescale: 1_000),
                duration: CMTime(seconds: bounds.1 - bounds.0, preferredTimescale: 1_000))
            let fallback = SpeechTimedTextSegmentation.segments(from: outside, fallbackRange: shortRange)
            precondition(fallback.count == 1 && fallback[0].text == "conteúdo preservado")
            precondition(fallback[0].startTime == 0 && fallback[0].endTime == 1)
        }

        let profile = UUID(), alternative = UUID()
        let embeddings: [String: [Float]] = ["A": [1, 0], "B": [0.99, 0.01]]
        precondition(FluidAudioDiarizationProvider.linkProfiles(embeddings,
            cleanDurations: ["A": 30, "B": 10], previousProfiles: [:]).isEmpty)
        let linked = FluidAudioDiarizationProvider.linkProfiles(embeddings, cleanDurations: ["A": 30, "B": 10],
            previousProfiles: [profile.uuidString: [1, 0], alternative.uuidString: [0.6, 0.8]])
        precondition(linked.isEmpty)
        let clear = FluidAudioDiarizationProvider.linkProfiles(["A": [1, 0], "B": [0.8, 0.6]],
            cleanDurations: ["A": 5, "B": 5], previousProfiles: [profile.uuidString: [1, 0]])
        precondition(clear == ["A": profile])
        let reciprocal = FluidAudioDiarizationProvider.linkProfiles(["A": [1, 0], "B": [0, 1]],
            cleanDurations: ["A": 5, "B": 5], previousProfiles: [profile.uuidString: [1, 0], alternative.uuidString: [0, 1]])
        precondition(reciprocal == ["A": profile, "B": alternative])
        let weighted = FluidAudioDiarizationProvider.weightedProfile([1, 0], weight: 100, adding: [0, 1], weight: 1)
        precondition(weighted[0] > 0.99 && weighted[1] < 0.02)

        var checkpoint = DiarizationCheckpoint(audioDuration: 600, expectedSpeakerCount: nil)
        checkpoint.speakerProfiles[profile.uuidString] = [1, 0]
        checkpoint.speakerProfileWeights?[profile.uuidString] = 120
        let decoded = try JSONDecoder().decode(DiarizationCheckpoint.self, from: JSONEncoder().encode(checkpoint))
        precondition(decoded == checkpoint && decoded.version == DiarizationCheckpoint.currentVersion)
        var legacyObject = try JSONSerialization.jsonObject(with: JSONEncoder().encode(checkpoint)) as! [String: Any]
        legacyObject["version"] = 4
        legacyObject.removeValue(forKey: "speakerProfileWeights")
        let legacy = try JSONDecoder().decode(DiarizationCheckpoint.self, from: JSONSerialization.data(withJSONObject: legacyObject))
        precondition(legacy.isReadable(audioDuration: 600, expectedSpeakerCount: nil))
        precondition(!legacy.isCompatible(audioDuration: 600, expectedSpeakerCount: nil))
        let audio = AudioAssetDescriptor(url: URL(fileURLWithPath: "/synthetic.caf"), duration: 600, format: "caf")
        let oldBytes = Array(SHA256.hash(data: Data("synthetic.caf|600.0|0".utf8)).prefix(16))
        let oldID = UUID(uuid: (oldBytes[0], oldBytes[1], oldBytes[2], oldBytes[3], oldBytes[4], oldBytes[5], oldBytes[6], oldBytes[7],
            oldBytes[8], oldBytes[9], oldBytes[10], oldBytes[11], oldBytes[12], oldBytes[13], oldBytes[14], oldBytes[15]))
        precondition(DiarizationSpeakerIdentity.stableID(audio: audio, index: 0) != oldID)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("prometheus-review-history-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let snapshot = DiarizationReviewSnapshot(id: UUID(), recordingID: UUID(), transcriptID: UUID(), createdAt: Date(timeIntervalSince1970: 0),
            previousAlgorithmVersion: 4, speakers: [.init(id: oldID, displayName: "Pessoa sintética", localLabel: "Voz 1", manuallyAdjusted: true)],
            assignments: [.init(segmentID: UUID(), speakerID: oldID, startTime: 0, endTime: 1)])
        let historyURL = try DiarizationReviewHistory.persist(snapshot, directory: directory)
        let restored = try JSONDecoder().decode(DiarizationReviewSnapshot.self, from: Data(contentsOf: historyURL))
        precondition(restored == snapshot)
        // A second write must fail, not replace the preserved history.
        do {
            _ = try DiarizationReviewHistory.persist(snapshot, directory: directory)
            preconditionFailure("History overwrite must be rejected")
        } catch { }
        try DiarizationReviewHistory.remove(recordingID: snapshot.recordingID, directory: directory)
        precondition(!FileManager.default.fileExists(atPath: historyURL.path))
        let fixtureURL = URL(fileURLWithPath: "MacChecks/fixtures/acoustic-reference-cases.json")
        let fixtures = try JSONDecoder().decode([AcousticReferenceCase].self, from: Data(contentsOf: fixtureURL))
        var reports: [AcousticReferenceReport] = []
        for fixture in fixtures {
            let report = try AcousticReferenceEvaluation.evaluate(duration: fixture.durationSeconds, reference: fixture.reference,
                predicted: fixture.predicted, predictedToReference: fixture.predictedToReference)
            let object = try JSONSerialization.jsonObject(with: AcousticReferenceEvaluation.encoded(report)) as! [String: Any]
            for (name, expected) in fixture.expected {
                guard let actual = (object[name] as? NSNumber)?.doubleValue else { preconditionFailure("Missing metric \(name)") }
                precondition(abs(actual - expected) < 0.000_001, "Synthetic fixture \(fixture.caseID) failed: \(name)")
            }
            precondition(object["reference"] == nil && object["predicted"] == nil && object["predictedToReference"] == nil)
            reports.append(report)
        }
        do {
            _ = try AcousticReferenceEvaluation.evaluate(duration: 1,
                reference: [.init(speakerID: "A", start: .nan, end: 1)], predicted: [], predictedToReference: [:])
            preconditionFailure("Invalid intervals must fail rather than affect the denominator")
        } catch AcousticReferenceEvaluation.EvaluationError.invalidInput { }
        struct Aggregate: Encodable {
            let syntheticFixturesOnly = true
            let acousticChecksPassed = true
            let reports: [AcousticReferenceReport]
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        print(String(decoding: try encoder.encode(Aggregate(reports: reports)), as: UTF8.self))
    }
}
