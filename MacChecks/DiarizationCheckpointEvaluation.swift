import Foundation

/// Decodes only timing/opaque voice IDs. Text, names, embeddings and reviews
/// in a native checkpoint are deliberately not part of this projection.
nonisolated enum DiarizationCheckpointEvaluation {
    struct Reference: Codable {
        let recordingID: UUID
        let durationSeconds: Double
        let reference: [AcousticReferenceInterval]
        let reviewStatus: String
        let reviewedDurationSeconds: Double
    }
    private struct Native: Decodable {
        let schemaVersion: Int
        let recordingID: UUID
        let duration: Double
        let isComplete: Bool
        let diarizationComplete: Bool?
        let diarizationData: Data?
    }
    private struct Acoustic: Decodable {
        struct Window: Decodable {
            struct Turn: Decodable {
                let speakerID: UUID
                let startTime: Double
                let endTime: Double
            }
            let index: Int
            let segments: [Turn]
        }
        let version: Int
        let audioDuration: Double
        let windows: [Window]
    }
    static func input(reference: Data, checkpoint: Data) throws -> DiarizationErrorInput {
        guard reference.count <= 16 * 1_024 * 1_024, checkpoint.count <= 64 * 1_024 * 1_024 else {
            throw DiarizationErrorEvaluation.Failure.invalidInput
        }
        let ref = try JSONDecoder().decode(Reference.self, from: reference)
        let native = try JSONDecoder().decode(Native.self, from: checkpoint)
        guard native.schemaVersion == 1, native.recordingID == ref.recordingID,
              ref.reviewStatus == "humanReviewed", ref.reviewedDurationSeconds.isFinite,
              abs(ref.reviewedDurationSeconds - ref.durationSeconds) < 0.01,
              native.isComplete, native.diarizationComplete == true,
              ref.durationSeconds.isFinite, ref.durationSeconds > 0, ref.durationSeconds <= 604_800,
              native.duration.isFinite, abs(native.duration - ref.durationSeconds) < 0.01,
              let bytes = native.diarizationData else { throw DiarizationErrorEvaluation.Failure.invalidInput }
        let acoustic = try JSONDecoder().decode(Acoustic.self, from: bytes)
        let count = Int(ceil(ref.durationSeconds / 600))
        guard (4...7).contains(acoustic.version), acoustic.audioDuration.isFinite,
              abs(acoustic.audioDuration - native.duration) < 0.01,
              acoustic.windows.count == count,
              Set(acoustic.windows.map(\.index)) == Set(0..<count),
              acoustic.windows.reduce(0, { $0 + $1.segments.count }) <= 100_000 else {
            throw DiarizationErrorEvaluation.Failure.invalidInput
        }
        var turns: [AcousticReferenceInterval] = []
        for window in acoustic.windows.sorted(by: { $0.index < $1.index }) {
            let start = Double(window.index) * 600
            let end = min(native.duration, start + 600)
            for turn in window.segments {
                guard turn.startTime.isFinite, turn.endTime.isFinite,
                      turn.startTime >= start, turn.endTime > turn.startTime, turn.endTime <= end else {
                    throw DiarizationErrorEvaluation.Failure.invalidInput
                }
                turns.append(.init(speakerID: turn.speakerID.uuidString,
                    start: turn.startTime, end: turn.endTime))
            }
        }
        return .init(durationSeconds: ref.durationSeconds, reference: ref.reference, predicted: turns)
    }
    static func template(checkpoint: Data) throws -> Data {
        guard checkpoint.count <= 64 * 1_024 * 1_024 else { throw DiarizationErrorEvaluation.Failure.invalidInput }
        let native = try JSONDecoder().decode(Native.self, from: checkpoint)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        // Validate native completeness without copying its predicted turns into
        // the human reference. The draft itself is explicitly NOT scoreable.
        let probe = Reference(recordingID: native.recordingID, durationSeconds: native.duration,
            reference: [], reviewStatus: "humanReviewed", reviewedDurationSeconds: native.duration)
        _ = try input(reference: encoder.encode(probe), checkpoint: checkpoint)
        return try encoder.encode(Reference(recordingID: native.recordingID, durationSeconds: native.duration,
            reference: [], reviewStatus: "draft", reviewedDurationSeconds: 0))
    }
}
