@preconcurrency import FluidAudio
import Foundation

nonisolated enum OnDeviceDiarizationError: LocalizedError, Sendable {
    case noSpeech
    case unavailable

    var errorDescription: String? {
        switch self {
        case .noSpeech:
            "Não foi possível encontrar fala suficiente para separar os falantes."
        case .unavailable:
            "A identificação local de falantes não pôde ser concluída. O áudio e a transcrição foram preservados."
        }
    }
}

/// Pipeline offline pyannote/WeSpeaker/VBx do FluidAudio. Os modelos podem ser
/// preparados uma vez pelo pacote, mas áudio, embeddings e clustering nunca
/// saem do aparelho.
actor FluidAudioDiarizationProvider: DiarizationProvider {
    func diarize(audio: AudioAssetDescriptor) async throws -> DiarizationDraft {
        try await diarize(
            audio: audio,
            expectedSpeakerCount: nil,
            progress: { _, _ in }
        )
    }

    func diarize(
        audio: AudioAssetDescriptor,
        expectedSpeakerCount: Int?,
        progress: @escaping @MainActor @Sendable (Double, String) -> Void
    ) async throws -> DiarizationDraft {
        var config = OfflineDiarizerConfig()
        if let expectedSpeakerCount, expectedSpeakerCount > 0 {
            config.clustering.numSpeakers = expectedSpeakerCount
        }

        let manager = OfflineDiarizerManager(config: config)
        await progress(0, "Preparando identificação local de falantes")
        try await manager.prepareModels()

        let prepared = try SegmentedAudioMaterializer.prepare(audio)
        defer { SegmentedAudioMaterializer.removeIfNeeded(prepared) }
        let result = try await manager.process(prepared.url) { completed, total in
            let fraction = Double(completed) / Double(max(1, total))
            Task { @MainActor in
                progress(fraction, "Identificando falantes • \(completed) de \(total)")
            }
        }
        guard !result.segments.isEmpty else { throw OnDeviceDiarizationError.noSpeech }

        var speakerIDs: [String: UUID] = [:]
        let rawSegments = result.segments
            .sorted { $0.startTimeSeconds < $1.startTimeSeconds }
            .map { segment -> DiarizationSegmentDraft in
                let speakerID = speakerIDs[segment.speakerId] ?? {
                    let id = UUID()
                    speakerIDs[segment.speakerId] = id
                    return id
                }()
                return DiarizationSegmentDraft(
                    speakerID: speakerID,
                    startTime: TimeInterval(segment.startTimeSeconds),
                    endTime: TimeInterval(segment.endTimeSeconds),
                    confidence: Double(segment.qualityScore)
                )
            }
        await progress(1, "Falantes identificados")
        return DiarizationDraft(
            segments: DiarizationPostProcessor.smoothAndMerge(rawSegments)
        )
    }
}

nonisolated enum DiarizationPostProcessor {
    static let shortFlipDuration: TimeInterval = 0.8
    static let mergeGap: TimeInterval = 0.35

    static func smoothAndMerge(
        _ input: [DiarizationSegmentDraft]
    ) -> [DiarizationSegmentDraft] {
        var smoothed = input.sorted { $0.startTime < $1.startTime }
        guard smoothed.count >= 3 else { return mergeConsecutive(smoothed) }

        for index in 1..<(smoothed.count - 1) {
            let previous = smoothed[index - 1]
            let current = smoothed[index]
            let next = smoothed[index + 1]
            if current.endTime - current.startTime < shortFlipDuration,
               previous.speakerID == next.speakerID,
               current.speakerID != previous.speakerID,
               current.startTime - previous.endTime <= mergeGap,
               next.startTime - current.endTime <= mergeGap {
                smoothed[index] = DiarizationSegmentDraft(
                    speakerID: previous.speakerID,
                    startTime: current.startTime,
                    endTime: current.endTime,
                    confidence: current.confidence
                )
            }
        }
        return mergeConsecutive(smoothed)
    }

    private static func mergeConsecutive(
        _ input: [DiarizationSegmentDraft]
    ) -> [DiarizationSegmentDraft] {
        var result: [DiarizationSegmentDraft] = []
        for segment in input {
            guard let previous = result.last,
                  previous.speakerID == segment.speakerID,
                  segment.startTime - previous.endTime <= mergeGap else {
                result.append(segment)
                continue
            }
            result[result.count - 1] = DiarizationSegmentDraft(
                speakerID: previous.speakerID,
                startTime: previous.startTime,
                endTime: max(previous.endTime, segment.endTime),
                confidence: [previous.confidence, segment.confidence]
                    .compactMap { $0 }
                    .min()
            )
        }
        return result
    }
}

nonisolated enum SpeakerTurnAligner {
    static func assign(
        transcriptSegments: [TranscriptSegmentDraft],
        diarizationSegments: [DiarizationSegmentDraft]
    ) -> [TranscriptSegmentDraft] {
        transcriptSegments.map { word in
            let speaker = diarizationSegments
                .map { turn in
                    (
                        turn,
                        max(
                            0,
                            min(word.endTime, turn.endTime)
                                - max(word.startTime, turn.startTime)
                        )
                    )
                }
                .max { $0.1 < $1.1 }
            return TranscriptSegmentDraft(
                startTime: word.startTime,
                endTime: word.endTime,
                text: word.text,
                speakerID: (speaker?.1 ?? 0) > 0 ? speaker?.0.speakerID : nil,
                confidence: word.confidence
            )
        }
    }
}
