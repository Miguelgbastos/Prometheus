import Foundation

nonisolated struct TranscriptionChunk: Codable, Sendable, Equatable, Identifiable {
    let index: Int
    let audioStart: TimeInterval
    let contentStart: TimeInterval
    let end: TimeInterval

    var id: Int { index }
    var duration: TimeInterval { max(0, end - audioStart) }
}

nonisolated struct TranscriptionChunkingPolicy: Sendable, Equatable {
    static let `default` = TranscriptionChunkingPolicy(chunkDuration: 60, overlap: 2)

    let chunkDuration: TimeInterval
    let overlap: TimeInterval

    func chunks(for duration: TimeInterval) -> [TranscriptionChunk] {
        guard duration.isFinite, duration > 0, chunkDuration > 0 else { return [] }
        let count = max(1, Int(ceil(duration / chunkDuration)))
        return (0..<count).map { index in
            let contentStart = TimeInterval(index) * chunkDuration
            return TranscriptionChunk(
                index: index,
                audioStart: max(0, contentStart - (index == 0 ? 0 : overlap)),
                contentStart: contentStart,
                end: min(duration, contentStart + chunkDuration)
            )
        }
    }
}

nonisolated struct MaterializedAudioChunk: Sendable, Equatable {
    let url: URL
    let shouldRemoveAfterUse: Bool
}

nonisolated protocol AudioChunkMaterializing: Sendable {
    func materialize(audio: AudioAssetDescriptor, chunk: TranscriptionChunk) async throws -> MaterializedAudioChunk
    func remove(_ chunk: MaterializedAudioChunk) async
}

nonisolated struct RecognizedAudioChunk: Sendable, Equatable {
    let text: String
    let segments: [TranscriptSegmentDraft]
}

nonisolated protocol SpeechChunkRecognizing: Sendable {
    func recognize(audioURL: URL, locale: Locale, timeout: TimeInterval) async throws -> RecognizedAudioChunk
}

nonisolated protocol TranscriptionRetryScheduling: Sendable {
    func sleep(for delay: Duration) async throws
}

nonisolated struct ContinuousTranscriptionRetryScheduler: TranscriptionRetryScheduling {
    func sleep(for delay: Duration) async throws {
        try await Task.sleep(for: delay)
    }
}

nonisolated struct TranscriptionRetryPolicy: Sendable, Equatable {
    static let `default` = TranscriptionRetryPolicy(maxRetries: 2, initialDelay: 1)

    let maxRetries: Int
    let initialDelay: TimeInterval

    func delay(beforeRetry retry: Int) -> Duration {
        .seconds(initialDelay * pow(2, Double(max(0, retry - 1))))
    }
}

nonisolated struct TranscriptionChunkCheckpoint: Codable, Sendable, Equatable {
    let chunk: TranscriptionChunk
    var attempts: Int
    var lastErrorMessage: String?
    var result: RecognizedAudioChunkCheckpoint?

    var isCompleted: Bool { result != nil }
}

nonisolated struct RecognizedAudioChunkCheckpoint: Codable, Sendable, Equatable {
    let text: String
    let segments: [TranscriptSegmentDraft]
}

nonisolated struct TranscriptionCheckpoint: Codable, Sendable, Equatable {
    static let currentVersion = 1

    let version: Int
    let audioDuration: TimeInterval
    let localeIdentifier: String
    var chunks: [TranscriptionChunkCheckpoint]

    init(audioDuration: TimeInterval, localeIdentifier: String, chunks: [TranscriptionChunk]) {
        version = Self.currentVersion
        self.audioDuration = audioDuration
        self.localeIdentifier = localeIdentifier
        self.chunks = chunks.map {
            TranscriptionChunkCheckpoint(chunk: $0, attempts: 0, lastErrorMessage: nil, result: nil)
        }
    }

    func isCompatible(audioDuration: TimeInterval, localeIdentifier: String, chunks: [TranscriptionChunk]) -> Bool {
        version == Self.currentVersion
            && abs(self.audioDuration - audioDuration) < 0.01
            && self.localeIdentifier == localeIdentifier
            && self.chunks.map(\.chunk) == chunks
    }
}

nonisolated struct ChunkedTranscriptionOutput: Sendable, Equatable {
    let text: String
    let segments: [TranscriptSegmentDraft]
    let checkpoint: TranscriptionCheckpoint
}

nonisolated enum SpeechFailureDisposition: Sendable {
    case silent
    case retryable(TranscriptionError)
    case fatal(TranscriptionError)
}

nonisolated enum TranscriptionErrorMapper {
    static func disposition(for error: Error) -> SpeechFailureDisposition {
        if let transcriptionError = error as? TranscriptionError {
            switch transcriptionError {
            case .serviceInterrupted, .timedOut:
                return .retryable(transcriptionError)
            default:
                return .fatal(transcriptionError)
            }
        }

        let nsError = error as NSError
        let domain = nsError.domain
        if domain == "kAFAssistantErrorDomain" && nsError.code == 1110 {
            return .silent
        }
        if domain == "kAFAssistantErrorDomain" && [1101, 1107].contains(nsError.code) {
            return .retryable(.serviceInterrupted)
        }
        return .fatal(.recognitionFailed)
    }

    static func userMessage(for error: Error) -> String {
        switch disposition(for: error) {
        case .silent:
            return ""
        case .retryable(let mapped), .fatal(let mapped):
            return mapped.localizedDescription
        }
    }
}

actor ChunkedTranscriptionEngine {
    private let recognizer: any SpeechChunkRecognizing
    private let materializer: any AudioChunkMaterializing
    private let scheduler: any TranscriptionRetryScheduling
    private let chunkingPolicy: TranscriptionChunkingPolicy
    private let retryPolicy: TranscriptionRetryPolicy

    init(
        recognizer: any SpeechChunkRecognizing,
        materializer: any AudioChunkMaterializing,
        scheduler: any TranscriptionRetryScheduling = ContinuousTranscriptionRetryScheduler(),
        chunkingPolicy: TranscriptionChunkingPolicy = .default,
        retryPolicy: TranscriptionRetryPolicy = .default
    ) {
        self.recognizer = recognizer
        self.materializer = materializer
        self.scheduler = scheduler
        self.chunkingPolicy = chunkingPolicy
        self.retryPolicy = retryPolicy
    }

    func transcribe(
        audio: AudioAssetDescriptor,
        locale: Locale,
        checkpoint initialCheckpoint: TranscriptionCheckpoint?,
        progress: @escaping @MainActor @Sendable (Double, String) -> Void,
        checkpointUpdated: @escaping @MainActor @Sendable (TranscriptionCheckpoint) throws -> Void
    ) async throws -> ChunkedTranscriptionOutput {
        let plans = chunkingPolicy.chunks(for: audio.duration)
        guard !plans.isEmpty else { throw TranscriptionError.unreadableAudio }

        let localeIdentifier = locale.identifier(.bcp47)
        var checkpoint: TranscriptionCheckpoint
        if let initialCheckpoint,
           initialCheckpoint.isCompatible(
               audioDuration: audio.duration,
               localeIdentifier: localeIdentifier,
               chunks: plans
           ) {
            checkpoint = initialCheckpoint
        } else {
            checkpoint = TranscriptionCheckpoint(
                audioDuration: audio.duration,
                localeIdentifier: localeIdentifier,
                chunks: plans
            )
            try await checkpointUpdated(checkpoint)
        }

        for position in checkpoint.chunks.indices {
            try Task.checkCancellation()
            guard !checkpoint.chunks[position].isCompleted else { continue }

            let plan = checkpoint.chunks[position].chunk
            await progress(
                Double(position) / Double(plans.count),
                "Transcrevendo trecho \(position + 1) de \(plans.count)"
            )
            let prepared = try await materializer.materialize(audio: audio, chunk: plan)

            do {
                var retries = 0
                while true {
                    try Task.checkCancellation()
                    checkpoint.chunks[position].attempts += 1
                    checkpoint.chunks[position].lastErrorMessage = nil
                    try await checkpointUpdated(checkpoint)

                    do {
                        let recognized = try await recognizer.recognize(
                            audioURL: prepared.url,
                            locale: locale,
                            timeout: TranscriptionTimeoutPolicy.timeout(forAudioDuration: plan.duration)
                        )
                        checkpoint.chunks[position].result = Self.offsetAndTrim(recognized, for: plan)
                        try await checkpointUpdated(checkpoint)
                        break
                    } catch {
                        if error is CancellationError { throw error }
                        switch TranscriptionErrorMapper.disposition(for: error) {
                        case .silent:
                            checkpoint.chunks[position].result = RecognizedAudioChunkCheckpoint(
                                text: "",
                                segments: []
                            )
                            try await checkpointUpdated(checkpoint)
                            break
                        case .retryable(let mapped) where retries < retryPolicy.maxRetries:
                            retries += 1
                            checkpoint.chunks[position].lastErrorMessage = mapped.localizedDescription
                            try await checkpointUpdated(checkpoint)
                            try await scheduler.sleep(for: retryPolicy.delay(beforeRetry: retries))
                        case .retryable(let mapped), .fatal(let mapped):
                            checkpoint.chunks[position].lastErrorMessage = mapped.localizedDescription
                            try await checkpointUpdated(checkpoint)
                            throw TranscriptionError.chunkFailed(
                                current: position + 1,
                                total: plans.count,
                                reason: mapped.localizedDescription
                            )
                        }
                    }
                }
            } catch {
                await materializer.remove(prepared)
                throw error
            }
            await materializer.remove(prepared)
        }

        let merged = TranscriptChunkMerger.merge(
            checkpoint.chunks.compactMap(\.result),
            audioDuration: audio.duration
        )
        await progress(1, "Transcrição concluída")
        return ChunkedTranscriptionOutput(
            text: merged.text,
            segments: merged.segments,
            checkpoint: checkpoint
        )
    }

    private static func offsetAndTrim(
        _ recognized: RecognizedAudioChunk,
        for chunk: TranscriptionChunk
    ) -> RecognizedAudioChunkCheckpoint {
        let offsetSegments = recognized.segments.compactMap { segment -> TranscriptSegmentDraft? in
            let start = max(0, segment.startTime + chunk.audioStart)
            let end = min(chunk.end, segment.endTime + chunk.audioStart)
            guard end >= start else { return nil }
            let midpoint = start + ((end - start) / 2)
            guard chunk.index == 0 || midpoint >= chunk.contentStart else { return nil }
            return TranscriptSegmentDraft(
                startTime: start,
                endTime: end,
                text: segment.text,
                speakerID: segment.speakerID,
                confidence: segment.confidence
            )
        }
        let text = offsetSegments.isEmpty
            ? (recognized.segments.isEmpty ? recognized.text : "")
            : offsetSegments.map(\.text).joined(separator: " ")
        return RecognizedAudioChunkCheckpoint(text: text, segments: offsetSegments)
    }
}

nonisolated enum TranscriptChunkMerger {
    static func merge(
        _ chunks: [RecognizedAudioChunkCheckpoint],
        audioDuration: TimeInterval
    ) -> RecognizedAudioChunk {
        var segments: [TranscriptSegmentDraft] = []
        var text = ""

        for chunk in chunks {
            for segment in chunk.segments {
                guard !isDuplicate(segment, in: segments) else { continue }
                segments.append(
                    TranscriptSegmentDraft(
                        startTime: max(0, min(audioDuration, segment.startTime)),
                        endTime: max(0, min(audioDuration, segment.endTime)),
                        text: segment.text,
                        speakerID: segment.speakerID,
                        confidence: segment.confidence
                    )
                )
            }
            text = mergeText(text, with: chunk.text)
        }
        return RecognizedAudioChunk(text: text, segments: segments.sorted { $0.startTime < $1.startTime })
    }

    private static func isDuplicate(
        _ candidate: TranscriptSegmentDraft,
        in existing: [TranscriptSegmentDraft]
    ) -> Bool {
        existing.suffix(12).contains {
            abs($0.startTime - candidate.startTime) < 0.75
                && normalized($0.text) == normalized(candidate.text)
        }
    }

    private static func mergeText(_ accumulated: String, with incoming: String) -> String {
        let currentWords = accumulated.split(whereSeparator: \.isWhitespace).map(String.init)
        let incomingWords = incoming.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !currentWords.isEmpty else { return incomingWords.joined(separator: " ") }
        guard !incomingWords.isEmpty else { return currentWords.joined(separator: " ") }

        let maximumOverlap = min(12, currentWords.count, incomingWords.count)
        let overlap = stride(from: maximumOverlap, through: 1, by: -1).first { count in
            zip(currentWords.suffix(count), incomingWords.prefix(count)).allSatisfy {
                normalized($0.0) == normalized($0.1)
            }
        } ?? 0
        return (currentWords + incomingWords.dropFirst(overlap)).joined(separator: " ")
    }

    private static func normalized(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "pt-BR"))
            .trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines))
    }
}
