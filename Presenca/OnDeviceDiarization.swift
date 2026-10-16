@preconcurrency import FluidAudio
import CryptoKit
import Foundation

nonisolated enum OnDeviceDiarizationError: LocalizedError, Sendable {
    case noSpeech
    case unavailable
    case modelsUnavailable

    var errorDescription: String? {
        switch self {
        case .noSpeech:
            "Não foi possível encontrar fala suficiente para separar os falantes."
        case .unavailable:
            "A identificação local de falantes não pôde ser concluída. O áudio e a transcrição foram preservados."
        case .modelsUnavailable:
            "Conecte ao Wi‑Fi para baixar os modelos locais de identificação de falantes."
        }
    }
}

/// A separação de falantes é um refinamento do texto, nunca uma condição para
/// preservar uma transcrição que já foi concluída no iPhone.
nonisolated enum DiarizationFallbackPolicy {
    static func shouldCompleteTranscript(after error: Error) -> Bool {
        !(error is CancellationError)
    }

    static func completionNotice(for error: Error) -> String {
        if case .modelsUnavailable = error as? OnDeviceDiarizationError {
            return "Transcrição concluída; a identificação de falantes será disponibilizada após baixar os modelos locais."
        }
        return "Transcrição concluída; a identificação de falantes pode ser tentada novamente depois."
    }
}

/// Uma referência conhecida em gravações antigas é um piso para o clustering,
/// nunca um teto. No fluxo normal o app deixa o motor detectar livremente.
nonisolated enum DiarizationSpeakerConstraintPolicy {
    static func minimum(from expectedSpeakerCount: Int?) -> Int? {
        guard let expectedSpeakerCount, expectedSpeakerCount > 0 else {
            return nil
        }
        return expectedSpeakerCount
    }
}

nonisolated struct DiarizationWindowCheckpoint: Codable, Sendable, Equatable {
    let index: Int
    let segments: [DiarizationSegmentDraft]
}

nonisolated struct DiarizationCheckpoint: Codable, Sendable, Equatable {
    // A versão 1 podia registrar uma janela que falhou como se estivesse
    // concluída, usando uma lista vazia de turns. Invalidamos esse checkpoint
    // para que uma nova tentativa nunca pule uma janela incompleta.
    static let currentVersion = 3

    let version: Int
    let audioDuration: TimeInterval
    let expectedSpeakerCount: Int?
    var windows: [DiarizationWindowCheckpoint]
    var speakerProfiles: [String: [Float]]
    var nextSpeakerIndex: Int

    init(audioDuration: TimeInterval, expectedSpeakerCount: Int?) {
        version = Self.currentVersion
        self.audioDuration = audioDuration
        self.expectedSpeakerCount = expectedSpeakerCount
        windows = []
        speakerProfiles = [:]
        nextSpeakerIndex = 0
    }

    func isCompatible(
        audioDuration: TimeInterval,
        expectedSpeakerCount: Int?
    ) -> Bool {
        version == Self.currentVersion
            && abs(self.audioDuration - audioDuration) < 0.01
            && self.expectedSpeakerCount == expectedSpeakerCount
    }
}

nonisolated enum DiarizationProgressPolicy {
    static func next(
        last: Double,
        candidate: Double,
        force: Bool
    ) -> Double? {
        let clamped = min(1, max(0, candidate))
        guard force || clamped >= last + 0.01 else { return nil }
        return max(last, clamped)
    }
}

private actor OrderedDiarizationProgress {
    private var lastFraction = -1.0
    private let callback: @Sendable (Double, String) async -> Void

    init(callback: @escaping @Sendable (Double, String) async -> Void) {
        self.callback = callback
    }

    func report(_ fraction: Double, label: String, force: Bool = false) async {
        guard let next = DiarizationProgressPolicy.next(
            last: lastFraction,
            candidate: fraction,
            force: force
        ) else { return }
        lastFraction = next
        await callback(lastFraction, label)
    }
}

nonisolated enum DiarizationSpeakerIdentity {
    static func stableID(audio: AudioAssetDescriptor, index: Int) -> UUID {
        let seed = "\(audio.url.lastPathComponent)|\(audio.duration)|\(index)"
        let bytes = Array(SHA256.hash(data: Data(seed.utf8)).prefix(16))
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }
}

/// Processa janelas de dez minutos e liga os clusters por similaridade de
/// embeddings. Cada janela concluída é persistível e o áudio nunca sai do app.
actor FluidAudioDiarizationProvider: DiarizationProvider {
    nonisolated var descriptor: DiarizationProviderDescriptor {
        .init(
            name: "FluidAudio",
            version: "0.14.7 • offline pyannote/WeSpeaker/VBx"
        )
    }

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
        progress: @escaping @Sendable (Double, String) async -> Void,
        checkpoint: DiarizationCheckpoint? = nil,
        windowCompleted: @escaping @Sendable (DiarizationCheckpoint) async throws -> Void = { _ in }
    ) async throws -> DiarizationDraft {
        let windows = TranscriptionChunkingPolicy(
            chunkDuration: 10 * 60,
            overlap: 0
        ).chunks(for: audio.duration)
        guard !windows.isEmpty else { throw OnDeviceDiarizationError.noSpeech }

        var state: DiarizationCheckpoint
        if let checkpoint,
           checkpoint.isCompatible(
               audioDuration: audio.duration,
               expectedSpeakerCount: expectedSpeakerCount
           ) {
            state = checkpoint
        } else {
            state = DiarizationCheckpoint(
                audioDuration: audio.duration,
                expectedSpeakerCount: expectedSpeakerCount
            )
        }

        var config = OfflineDiarizerConfig()
        if let minimum = DiarizationSpeakerConstraintPolicy.minimum(
            from: expectedSpeakerCount
        ) {
            config = config.withSpeakers(min: minimum)
        }

        let manager = OfflineDiarizerManager(config: config)
        let reporter = OrderedDiarizationProgress(callback: progress)
        await reporter.report(
            0,
            label: "Preparando identificação local de falantes",
            force: true
        )
        do {
            try await manager.prepareModels()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw OnDeviceDiarizationError.modelsUnavailable
        }

        let materializer = SegmentedAudioChunkMaterializer()
        for window in windows where !state.windows.contains(where: {
            $0.index == window.index
        }) {
            try Task.checkCancellation()
            let prepared = try await materializer.materialize(
                audio: audio,
                chunk: window
            )
            let result: DiarizationResult
            do {
                result = try await manager.process(prepared.url) { completed, total in
                    let local = Double(completed) / Double(max(1, total))
                    let overall = (Double(window.index) + local)
                        / Double(windows.count)
                    Task {
                        await reporter.report(
                            overall,
                            label: "Identificando falantes • janela \(window.index + 1) de \(windows.count)"
                        )
                    }
                }
            } catch is CancellationError {
                await materializer.remove(prepared)
                throw CancellationError()
            } catch {
                await materializer.remove(prepared)
                // `state` contém somente as janelas que chegaram a produzir
                // um resultado. Como cada uma já foi persistida pelo callback,
                // uma tentativa posterior pode retomar daqui. Não escrever a
                // janela atual como vazia: isso a faria parecer concluída e
                // impediria que ela fosse refeita.
                throw OnDeviceDiarizationError.unavailable
            }
            await materializer.remove(prepared)
            try Task.checkCancellation()

            let localSpeakers = result.segments
                .sorted { $0.startTimeSeconds < $1.startTimeSeconds }
                .reduce(into: [String]()) { values, segment in
                    if !values.contains(segment.speakerId) {
                        values.append(segment.speakerId)
                    }
                }
            var mapping: [String: UUID] = [:]
            var claimedGlobalProfiles = Set<String>()
            for localSpeaker in localSpeakers {
                let embedding = result.speakerDatabase?[localSpeaker] ?? []
                let matched = Self.bestMatch(
                    for: embedding,
                    profiles: state.speakerProfiles,
                    excluding: claimedGlobalProfiles
                )
                let globalID: UUID
                if let matched, matched.similarity >= 0.68,
                   let id = UUID(uuidString: matched.id) {
                    globalID = id
                    claimedGlobalProfiles.insert(matched.id)
                    state.speakerProfiles[matched.id] = Self.average(
                        state.speakerProfiles[matched.id] ?? [],
                        embedding
                    )
                } else {
                    globalID = DiarizationSpeakerIdentity.stableID(
                        audio: audio,
                        index: state.nextSpeakerIndex
                    )
                    state.nextSpeakerIndex += 1
                    state.speakerProfiles[globalID.uuidString] = embedding
                }
                mapping[localSpeaker] = globalID
            }

            let globalSegments = result.segments.compactMap {
                segment -> DiarizationSegmentDraft? in
                guard let speakerID = mapping[segment.speakerId] else { return nil }
                return DiarizationSegmentDraft(
                    speakerID: speakerID,
                    startTime: window.audioStart
                        + TimeInterval(segment.startTimeSeconds),
                    endTime: min(
                        audio.duration,
                        window.audioStart + TimeInterval(segment.endTimeSeconds)
                    ),
                    confidence: Double(segment.qualityScore)
                )
            }
            state.windows.append(
                DiarizationWindowCheckpoint(
                    index: window.index,
                    segments: DiarizationPostProcessor.smoothAndMerge(
                        globalSegments
                    )
                )
            )
            state.windows.sort { $0.index < $1.index }
            try await windowCompleted(state)
            await reporter.report(
                Double(state.windows.count) / Double(windows.count),
                label: "Falantes • janela \(state.windows.count) de \(windows.count)",
                force: true
            )
        }

        let segments = DiarizationPostProcessor.smoothAndMerge(
            state.windows.flatMap(\.segments)
        )
        guard !segments.isEmpty else { throw OnDeviceDiarizationError.noSpeech }
        await reporter.report(1, label: "Falantes identificados", force: true)
        return DiarizationDraft(segments: segments)
    }

    nonisolated static func bestMatch(
        for embedding: [Float],
        profiles: [String: [Float]],
        excluding excludedProfiles: Set<String> = []
    ) -> (id: String, similarity: Double)? {
        guard !embedding.isEmpty else { return nil }
        return profiles.compactMap { id, profile in
            guard !excludedProfiles.contains(id), profile.count == embedding.count else {
                return nil
            }
            return (id, cosine(embedding, profile))
        }
        .max { $0.1 < $1.1 }
    }

    nonisolated private static func cosine(
        _ lhs: [Float],
        _ rhs: [Float]
    ) -> Double {
        var dot = 0.0
        var lhsNorm = 0.0
        var rhsNorm = 0.0
        for (left, right) in zip(lhs, rhs) {
            dot += Double(left * right)
            lhsNorm += Double(left * left)
            rhsNorm += Double(right * right)
        }
        guard lhsNorm > 0, rhsNorm > 0 else { return 0 }
        return dot / (sqrt(lhsNorm) * sqrt(rhsNorm))
    }

    nonisolated private static func average(
        _ lhs: [Float],
        _ rhs: [Float]
    ) -> [Float] {
        guard lhs.count == rhs.count, !lhs.isEmpty else { return rhs }
        return zip(lhs, rhs).map { ($0 + $1) / 2 }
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
