import Foundation

@main struct DiarizationErrorChecks {
    static func turn(_ id: String, _ start: Double, _ end: Double) -> AcousticReferenceInterval {
        .init(speakerID: id, start: start, end: end)
    }
    static func score(_ refs: [AcousticReferenceInterval], _ hyps: [AcousticReferenceInterval],
        duration: Double = 10) throws -> DiarizationErrorReport {
        try DiarizationErrorEvaluation.evaluate(.init(durationSeconds: duration, reference: refs, predicted: hyps))
    }
    static func equal(_ a: Double?, _ b: Double) { precondition(a.map { abs($0 - b) < 1e-9 } == true) }
    static func main() throws {
        try checkpointAdapterChecks()
        let reference = [turn("A", 0, 5), turn("B", 5, 10)]
        equal(try score(reference, [turn("z", 0, 5), turn("x", 5, 10)]).diarizationErrorRate, 0)
        let merged = try score(reference, [turn("x", 0, 10)])
        equal(merged.confusionSpeakerSeconds, 5); equal(merged.diarizationErrorRate, 0.5)
        let split = try score([turn("A", 0, 10)], [turn("x", 0, 5), turn("y", 5, 10)])
        equal(split.diarizationErrorRate, 0.5)
        let missed = try score(reference, [])
        equal(missed.missedSpeakerSeconds, 10); equal(missed.diarizationErrorRate, 1)
        let falseAlarm = try score([turn("A", 0, 2)], [turn("x", 0, 10)])
        equal(falseAlarm.falseAlarmSpeakerSeconds, 8); equal(falseAlarm.diarizationErrorRate, 4)
        let overlap = try score([turn("A", 0, 10), turn("B", 5, 10)], [turn("x", 0, 10)])
        equal(overlap.referenceSpeakerSeconds, 15); equal(overlap.missedSpeakerSeconds, 5)
        equal(overlap.diarizationErrorRate, 1.0 / 3); equal(overlap.overlapRecall, 0)
        precondition(overlap.overlapPrecision == nil)
        let perfectOverlap = try score([turn("A", 0, 10), turn("B", 5, 10)],
            [turn("x", 0, 10), turn("y", 5, 10)])
        equal(perfectOverlap.diarizationErrorRate, 0); equal(perfectOverlap.overlapRecall, 1)
        equal(perfectOverlap.overlapPrecision, 1)
        let extra = try score([turn("A", 0, 10)], [turn("x", 0, 10), turn("y", 0, 10)])
        equal(extra.falseAlarmSpeakerSeconds, 10); equal(extra.diarizationErrorRate, 1)
        let duplicate = try score([turn("A", 0, 10), turn("A", 2, 8)],
            [turn("x", 0, 10), turn("x", 0, 10)])
        equal(duplicate.referenceSpeakerSeconds, 10); equal(duplicate.diarizationErrorRate, 0)
        let silence = try score([], [turn("private-label", 0, 10)])
        precondition(silence.diarizationErrorRate == nil); equal(silence.falseAlarmSpeakerSeconds, 10)
        let json = String(decoding: try JSONEncoder().encode(silence), as: UTF8.self)
        precondition(!json.contains("private-label") && !json.contains("speakerID"))
        // A change of identity halfway through cannot be hidden by renaming
        // clusters separately in each window; counts remain correct (two).
        let swapped = try score([turn("A", 0, 5), turn("B", 5, 10)],
            [turn("x", 0, 2.5), turn("y", 2.5, 5), turn("y", 5, 7.5), turn("x", 7.5, 10)])
        equal(swapped.confusionSpeakerSeconds, 5)
        for invalid in [turn("", 0, 1), turn("x", -1, 1), turn("x", 1, 1),
            turn("x", 0, 11), turn("x", .nan, 1), turn("x", 0, .infinity)] {
            do { _ = try score([invalid], []); preconditionFailure("Invalid input accepted") }
            catch DiarizationErrorEvaluation.Failure.invalidInput { }
        }
        do {
            _ = try score((0...128).map { turn(String($0), 0, 1) }, [])
            preconditionFailure("Unbounded labels accepted")
        } catch DiarizationErrorEvaluation.Failure.invalidInput { }
        // Independent exhaustive assignment oracle, deterministic matrices.
        func best(_ matrix: [[Double]], _ row: Int, _ remaining: [Int]) -> Double {
            guard row < matrix.count else { return 0 }
            return remaining.map { column in
                matrix[row][column] + best(matrix, row + 1, remaining.filter { $0 != column })
            }.max() ?? 0
        }
        for size in 1...6 {
            for seed in 0..<20 {
                let matrix = (0..<size).map { i in (0..<size).map { j in Double((i * 17 + j * 31 + seed * (i + j + 3)) % 23) / 3 } }
                let assignment = DiarizationErrorEvaluation.maximumAssignment(matrix)
                precondition(Set(assignment).count == size)
                equal(matrix.indices.reduce(0) { $0 + matrix[$1][assignment[$1]] }, best(matrix, 0, Array(0..<size)))
            }
        }
        print("PASS: DER, overlap, merge/split, global identity, silence, privacy and optimal assignment (120 exhaustive controls).")
    }

    static func checkpointAdapterChecks() throws {
        let recording = UUID(), voice = UUID()
        let reference = try JSONSerialization.data(withJSONObject: ["recordingID": recording.uuidString,
            "durationSeconds": 10, "reviewStatus": "humanReviewed", "reviewedDurationSeconds": 10,
            "reference": [["speakerID": "A", "start": 0, "end": 10]]])
        let acoustic: [String: Any] = ["version": 7, "audioDuration": 10,
            "speakerProfiles": ["private-embedding": [0.1, 0.9]],
            "windows": [["index": 0, "segments": [["speakerID": voice.uuidString, "startTime": 0, "endTime": 10]]]]]
        let inner = try JSONSerialization.data(withJSONObject: acoustic)
        let native: [String: Any] = ["schemaVersion": 1, "recordingID": recording.uuidString,
            "duration": 10, "isComplete": true, "diarizationComplete": true,
            "diarizationData": inner.base64EncodedString(), "speakerNames": [voice.uuidString: "private-name"],
            "chunks": [["text": "private-text"]]]
        let input = try DiarizationCheckpointEvaluation.input(reference: reference,
            checkpoint: JSONSerialization.data(withJSONObject: native))
        let draft = try DiarizationCheckpointEvaluation.template(checkpoint: JSONSerialization.data(withJSONObject: native))
        let draftObject = try JSONDecoder().decode(DiarizationCheckpointEvaluation.Reference.self, from: draft)
        precondition(draftObject.reference.isEmpty && draftObject.reviewStatus == "draft" && draftObject.reviewedDurationSeconds == 0)
        do {
            _ = try DiarizationCheckpointEvaluation.input(reference: draft,
                checkpoint: JSONSerialization.data(withJSONObject: native))
            preconditionFailure("Unreviewed reference accepted")
        } catch { }
        let report = try DiarizationErrorEvaluation.evaluate(input)
        equal(report.diarizationErrorRate, 0)
        let output = String(decoding: try JSONEncoder().encode(report), as: UTF8.self)
        for secret in ["private-embedding", "private-name", "private-text", recording.uuidString, voice.uuidString] {
            precondition(!output.contains(secret))
        }
        for (key, value) in [("schemaVersion", 2 as Any), ("recordingID", UUID().uuidString as Any),
            ("duration", 11 as Any), ("isComplete", false as Any), ("diarizationComplete", false as Any),
            ("diarizationData", "bad-base64" as Any)] {
            var changed = native; changed[key] = value
            do {
                _ = try DiarizationCheckpointEvaluation.input(reference: reference,
                    checkpoint: JSONSerialization.data(withJSONObject: changed))
                preconditionFailure("Invalid checkpoint accepted")
            } catch { }
        }
        for windows: [[String: Any]] in [[], [["index": 1, "segments": []]],
            [["index": 0, "segments": [["speakerID": voice.uuidString, "startTime": 0, "endTime": 11]]]]] {
            var changed = acoustic; changed["windows"] = windows
            var outer = native
            outer["diarizationData"] = try JSONSerialization.data(withJSONObject: changed).base64EncodedString()
            do {
                _ = try DiarizationCheckpointEvaluation.input(reference: reference,
                    checkpoint: JSONSerialization.data(withJSONObject: outer))
                preconditionFailure("Invalid window accepted")
            } catch { }
        }
        print("PASS: native checkpoint binding, completion, ownership and private-field exclusion.")
    }
}
