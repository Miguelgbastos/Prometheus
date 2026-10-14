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
    let provider: SpeechRecognitionProviderDescriptor?

    init(
        text: String,
        segments: [TranscriptSegmentDraft],
        provider: SpeechRecognitionProviderDescriptor? = nil
    ) {
        self.text = text
        self.segments = segments
        self.provider = provider
    }
}

nonisolated struct SpeechRecognitionProviderDescriptor: Codable, Sendable, Equatable, Hashable {
    let name: String
    let version: String
}

nonisolated protocol SpeechChunkRecognizing: Sendable {
    func recognize(
        audioURL: URL,
        locale: Locale,
        timeout: TimeInterval,
        progress: @escaping @Sendable (TimeInterval, RecognizedAudioChunk?) async -> Void
    ) async throws -> RecognizedAudioChunk
}

nonisolated protocol AudioEnergyMeasuring: Sendable {
    func isSilent(audioURL: URL) async throws -> Bool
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
    static let `default` = TranscriptionRetryPolicy(maxAttempts: 4, initialDelay: 1)

    let maxAttempts: Int
    let initialDelay: TimeInterval

    func delay(beforeRetry retry: Int) -> Duration {
        .seconds(initialDelay * pow(2, Double(max(0, retry - 1))))
    }
}

nonisolated struct TranscriptionChunkCheckpoint: Codable, Sendable, Equatable {
    let chunk: TranscriptionChunk
    var attempts: Int
    var lastErrorMessage: String?
    /// Categoria estável, sem texto cru do sistema nem conteúdo do áudio. Ela
    /// permite diagnosticar uma falha posterior sem comprometer a privacidade
    /// do checkpoint local.
    var lastFailureDiagnostic: TranscriptionFailureDiagnostic?
    /// Mantém a natureza da última falha sem confundi-la com um trecho
    /// silencioso, que é o único caso válido de resultado vazio.
    var lastErrorRetryable: Bool?
    var result: RecognizedAudioChunkCheckpoint?

    var isCompleted: Bool { result != nil }
}

nonisolated struct RecognizedAudioChunkCheckpoint: Codable, Sendable, Equatable {
    let text: String
    let segments: [TranscriptSegmentDraft]
    let provider: SpeechRecognitionProviderDescriptor?

    init(
        text: String,
        segments: [TranscriptSegmentDraft],
        provider: SpeechRecognitionProviderDescriptor? = nil
    ) {
        self.text = text
        self.segments = segments
        self.provider = provider
    }

    private enum CodingKeys: String, CodingKey {
        case text, segments, provider
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        text = try container.decode(String.self, forKey: .text)
        segments = try container.decode([TranscriptSegmentDraft].self, forKey: .segments)
        provider = try container.decodeIfPresent(SpeechRecognitionProviderDescriptor.self, forKey: .provider)
    }
}

nonisolated struct TranscriptionCheckpoint: Codable, Sendable, Equatable {
    /// A versão 3 deixa de representar falhas como resultados vazios. Checkpoints
    /// antigos são descartados com segurança e o áudio original é reprocessado.
    static let currentVersion = 3

    let version: Int
    let audioDuration: TimeInterval
    let localeIdentifier: String
    var chunks: [TranscriptionChunkCheckpoint]

    init(audioDuration: TimeInterval, localeIdentifier: String, chunks: [TranscriptionChunk]) {
        version = Self.currentVersion
        self.audioDuration = audioDuration
        self.localeIdentifier = localeIdentifier
        self.chunks = chunks.map {
            TranscriptionChunkCheckpoint(
                chunk: $0,
                attempts: 0,
                lastErrorMessage: nil,
                lastFailureDiagnostic: nil,
                lastErrorRetryable: nil,
                result: nil
            )
        }
    }

    func isCompatible(audioDuration: TimeInterval, localeIdentifier: String, chunks: [TranscriptionChunk]) -> Bool {
        version == Self.currentVersion
            && abs(self.audioDuration - audioDuration) < 0.01
            && self.localeIdentifier == localeIdentifier
            && self.chunks.map(\.chunk) == chunks
    }

    /// Uma ação explícita do usuário reinicia apenas os trechos que não foram
    /// concluídos. O texto já persistido continua sendo uma recuperação válida.
    @discardableResult
    mutating func resetIncompleteChunksForManualRetry() -> Bool {
        var changed = false
        for position in chunks.indices where !chunks[position].isCompleted {
            chunks[position].attempts = 0
            chunks[position].lastErrorMessage = nil
            chunks[position].lastFailureDiagnostic = nil
            chunks[position].lastErrorRetryable = nil
            changed = true
        }
        return changed
    }
}

nonisolated struct ChunkedTranscriptionOutput: Sendable, Equatable {
    let text: String
    let segments: [TranscriptSegmentDraft]
    let checkpoint: TranscriptionCheckpoint
    let providers: Set<SpeechRecognitionProviderDescriptor>
}

nonisolated enum SpeechFailureDisposition: Sendable {
    case silent
    case retryable(TranscriptionError)
    case fatal(TranscriptionError)
}

/// Identificadores persistidos somente no checkpoint local. Deliberadamente
/// não incluem domínio, código ou descrição crua de `NSError`, que podem mudar
/// entre versões do iOS e não ajudam quem está usando o app.
nonisolated enum TranscriptionFailureDiagnostic: String, Codable, Sendable, Equatable {
    case authorizationDenied
    case assetsNotReady
    case audioUnreadable
    case insufficientContent
    case recognitionUnavailable
    case speechServiceInterrupted
    case timedOut
    case unexpectedAppleSpeechFailure
    case unknown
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

    static func isRetryable(_ error: Error) -> Bool {
        if let transcriptionError = error as? TranscriptionError {
            return transcriptionError.isRetryable
        }
        if case .retryable = disposition(for: error) { return true }
        return false
    }

    static func diagnostic(for error: Error) -> TranscriptionFailureDiagnostic {
        if let transcriptionError = error as? TranscriptionError {
            switch transcriptionError {
            case .authorizationDenied:
                return .authorizationDenied
            case .assetsNotReady, .unsupportedLocale:
                return .assetsNotReady
            case .unreadableAudio:
                return .audioUnreadable
            case .insufficientContent:
                return .insufficientContent
            case .unavailable:
                return .recognitionUnavailable
            case .serviceInterrupted, .diarizationFailed, .diarizationModelsUnavailable:
                return .speechServiceInterrupted
            case .timedOut:
                return .timedOut
            case .recognitionFailed, .chunkFailed:
                return .unexpectedAppleSpeechFailure
            }
        }

        let nsError = error as NSError
        if nsError.domain == "kAFAssistantErrorDomain", [1101, 1107].contains(nsError.code) {
            return .speechServiceInterrupted
        }
        if nsError.domain == "kAFAssistantErrorDomain" {
            return .unexpectedAppleSpeechFailure
        }
        return .unknown
    }
}

private actor ChunkLiveProgressState {
    private var latestElapsed: TimeInterval = -1
    private var isOpen = true

    func accepts(_ elapsed: TimeInterval) -> Bool {
        guard isOpen else { return false }
        guard elapsed >= latestElapsed else { return false }
        latestElapsed = elapsed
        return true
    }

    func close() {
        isOpen = false
    }
}

actor ChunkedTranscriptionEngine {
    private let recognizer: any SpeechChunkRecognizing
    private let materializer: any AudioChunkMaterializing
    private let energyMeter: any AudioEnergyMeasuring
    private let scheduler: any TranscriptionRetryScheduling
    private let chunkingPolicy: TranscriptionChunkingPolicy
    private let retryPolicy: TranscriptionRetryPolicy

    init(
        recognizer: any SpeechChunkRecognizing,
        materializer: any AudioChunkMaterializing,
        energyMeter: any AudioEnergyMeasuring = AVAudioFileEnergyMeter(),
        scheduler: any TranscriptionRetryScheduling = ContinuousTranscriptionRetryScheduler(),
        chunkingPolicy: TranscriptionChunkingPolicy = .default,
        retryPolicy: TranscriptionRetryPolicy = .default
    ) {
        self.recognizer = recognizer
        self.materializer = materializer
        self.energyMeter = energyMeter
        self.scheduler = scheduler
        self.chunkingPolicy = chunkingPolicy
        self.retryPolicy = retryPolicy
    }

    func transcribe(
        audio: AudioAssetDescriptor,
        locale: Locale,
        checkpoint initialCheckpoint: TranscriptionCheckpoint?,
        progress: @escaping @Sendable (Double, String) async -> Void,
        checkpointUpdated: @escaping @Sendable (TranscriptionCheckpoint) async throws -> Void,
        liveResult: @escaping @Sendable (RecognizedAudioChunk) async -> Void = { _ in }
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
                if try await energyMeter.isSilent(audioURL: prepared.url) {
                    checkpoint.chunks[position].result = RecognizedAudioChunkCheckpoint(
                        text: "",
                        segments: []
                    )
                    checkpoint.chunks[position].lastErrorMessage = nil
                    checkpoint.chunks[position].lastFailureDiagnostic = nil
                    checkpoint.chunks[position].lastErrorRetryable = nil
                    try await checkpointUpdated(checkpoint)
                    await materializer.remove(prepared)
                    continue
                }

                var attempts = checkpoint.chunks[position].attempts
                recognitionLoop: while attempts < retryPolicy.maxAttempts {
                    try Task.checkCancellation()
                    attempts += 1
                    let completedResults = checkpoint.chunks.compactMap(\.result)
                    let liveProgressState = ChunkLiveProgressState()

                    do {
                        let recognized = try await recognizer.recognize(
                            audioURL: prepared.url,
                            locale: locale,
                            timeout: TranscriptionTimeoutPolicy.timeout(forAudioDuration: plan.duration),
                            progress: { elapsed, partial in
                                guard await liveProgressState.accepts(elapsed) else { return }
                                let absoluteTime = max(
                                    plan.contentStart,
                                    min(audio.duration, plan.audioStart + max(0, elapsed))
                                )
                                let value = absoluteTime / max(1, audio.duration)
                                await progress(
                                    value,
                                    "Trecho \(position + 1) de \(plans.count) • \(Self.clock(absoluteTime)) de \(Self.clock(audio.duration))"
                                )
                                if let partial {
                                    let partialCheckpoint = Self.offsetAndTrim(
                                        partial,
                                        for: plan
                                    )
                                    let merged = TranscriptChunkMerger.merge(
                                        completedResults + [partialCheckpoint],
                                        audioDuration: audio.duration
                                    )
                                    await liveResult(merged)
                                }
                            }
                        )
                        await liveProgressState.close()
                        checkpoint.chunks[position].attempts = attempts
                        checkpoint.chunks[position].lastErrorMessage = nil
                        checkpoint.chunks[position].lastFailureDiagnostic = nil
                        checkpoint.chunks[position].lastErrorRetryable = nil
                        checkpoint.chunks[position].result = Self.offsetAndTrim(recognized, for: plan)
                        try await checkpointUpdated(checkpoint)
                        break recognitionLoop
                    } catch {
                        await liveProgressState.close()
                        if error is CancellationError { throw error }
                        switch TranscriptionErrorMapper.disposition(for: error) {
                        case .silent:
                            checkpoint.chunks[position].attempts = attempts
                            checkpoint.chunks[position].lastErrorMessage = nil
                            checkpoint.chunks[position].lastFailureDiagnostic = nil
                            checkpoint.chunks[position].lastErrorRetryable = nil
                            checkpoint.chunks[position].result = RecognizedAudioChunkCheckpoint(
                                text: "",
                                segments: []
                            )
                            try await checkpointUpdated(checkpoint)
                            break recognitionLoop
                        case .retryable where attempts < retryPolicy.maxAttempts:
                            try await scheduler.sleep(for: retryPolicy.delay(beforeRetry: attempts))
                        case .retryable(let mapped):
                            checkpoint.chunks[position].attempts = attempts
                            checkpoint.chunks[position].lastErrorMessage =
                                mapped.localizedDescription
                            checkpoint.chunks[position].lastFailureDiagnostic =
                                TranscriptionErrorMapper.diagnostic(for: error)
                            checkpoint.chunks[position].lastErrorRetryable = true
                            checkpoint.chunks[position].result = nil
                            try await checkpointUpdated(checkpoint)
                            break recognitionLoop
                        case .fatal(let mapped):
                            checkpoint.chunks[position].attempts = attempts
                            checkpoint.chunks[position].lastErrorMessage =
                                mapped.localizedDescription
                            checkpoint.chunks[position].lastFailureDiagnostic =
                                TranscriptionErrorMapper.diagnostic(for: error)
                            checkpoint.chunks[position].lastErrorRetryable = false
                            checkpoint.chunks[position].result = nil
                            try await checkpointUpdated(checkpoint)
                            break recognitionLoop
                        }
                    }
                }
                if !checkpoint.chunks[position].isCompleted,
                   checkpoint.chunks[position].lastErrorMessage == nil {
                    checkpoint.chunks[position].attempts = attempts
                    checkpoint.chunks[position].lastErrorMessage =
                        TranscriptionError.serviceInterrupted.localizedDescription
                    checkpoint.chunks[position].lastFailureDiagnostic = .speechServiceInterrupted
                    checkpoint.chunks[position].lastErrorRetryable = true
                    try await checkpointUpdated(checkpoint)
                }
            } catch {
                await materializer.remove(prepared)
                throw error
            }
            await materializer.remove(prepared)
        }

        if let failedChunk = checkpoint.chunks.first(where: { !$0.isCompleted }) {
            let reason = failedChunk.lastErrorMessage
                ?? TranscriptionError.serviceInterrupted.localizedDescription
            // O limite global deste trecho já foi atingido. A retomada
            // automática não deve girar em falso; a ação manual limpa apenas
            // este checkpoint e permite uma nova tentativa deliberada.
            throw TranscriptionError.chunkFailed(
                current: failedChunk.chunk.index + 1,
                total: checkpoint.chunks.count,
                reason: reason,
                retryable: false
            )
        }

        let merged = TranscriptChunkMerger.merge(
            checkpoint.chunks.compactMap(\.result),
            audioDuration: audio.duration
        )
        await progress(1, "Transcrição concluída")
        return ChunkedTranscriptionOutput(
            text: merged.text,
            segments: merged.segments,
            checkpoint: checkpoint,
            providers: Set(checkpoint.chunks.compactMap(\.result?.provider))
        )
    }

    nonisolated private static func offsetAndTrim(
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
        return RecognizedAudioChunkCheckpoint(
            text: text,
            segments: offsetSegments,
            provider: recognized.provider
        )
    }

    nonisolated private static func clock(_ duration: TimeInterval) -> String {
        let seconds = max(0, Int(duration.rounded(.down)))
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }
}

nonisolated enum TranscriptChunkMerger {
    static func merge(
        _ chunks: [RecognizedAudioChunkCheckpoint],
        audioDuration: TimeInterval
    ) -> RecognizedAudioChunk {
        var segments: [TranscriptSegmentDraft] = []
        var fallbackText = ""
        var hasUntimedContent = false

        for chunk in chunks {
            if chunk.segments.isEmpty,
               !chunk.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                hasUntimedContent = true
            }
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
            fallbackText = mergeText(fallbackText, with: chunk.text)
        }
        let ordered = segments.sorted { $0.startTime < $1.startTime }
        let text = ordered.isEmpty || hasUntimedContent
            ? fallbackText
            : ordered.reduce(into: "") { result, segment in
                result = appendWord(segment.text, to: result)
            }
        return RecognizedAudioChunk(
            text: text,
            segments: ordered
        )
    }

    private static func isDuplicate(
        _ candidate: TranscriptSegmentDraft,
        in existing: [TranscriptSegmentDraft]
    ) -> Bool {
        existing.suffix(12).contains {
            let timingMatches = min($0.endTime, candidate.endTime)
                >= max($0.startTime, candidate.startTime) - 0.15
            return timingMatches
                && normalized($0.text) == normalized(candidate.text)
        }
    }

    private static func appendWord(_ word: String, to text: String) -> String {
        guard !text.isEmpty else { return word }
        guard let first = word.unicodeScalars.first,
              CharacterSet.punctuationCharacters.contains(first) else {
            return text + " " + word
        }
        return text + word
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
