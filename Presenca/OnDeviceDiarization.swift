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
    static func configuration(expectedSpeakerCount: Int?) -> OfflineDiarizerConfig {
        var config = OfflineDiarizerConfig()
        // FluidAudio 0.15.6: atribuição injetiva entre as vozes locais de uma
        // mesma janela. Sem isso, dois interlocutores podiam virar um grupo.
        config.clustering.constrainedAssignment = true
        if let minimum = minimum(from: expectedSpeakerCount) { config = config.withSpeakers(min: minimum) }
        return config
    }
    static func minimum(from expectedSpeakerCount: Int?) -> Int? {
        guard let expectedSpeakerCount, expectedSpeakerCount > 0 else {
            return nil
        }
        return expectedSpeakerCount
    }
}

/// Janelas longas mantêm o custo de processamento previsível. A sobreposição
/// anterior dá contexto acústico à janela seguinte, sem duplicar turns no
/// resultado final: cada janela só publica sua faixa de conteúdo.
nonisolated enum DiarizationWindowingPolicy {
    static let chunkDuration: TimeInterval = 10 * 60
    static let overlap: TimeInterval = 20

    static func chunks(for duration: TimeInterval) -> [TranscriptionChunk] {
        TranscriptionChunkingPolicy(
            chunkDuration: chunkDuration,
            overlap: overlap
        ).chunks(for: duration)
    }

    static func contentSegment(
        from segment: DiarizationSegmentDraft,
        in window: TranscriptionChunk
    ) -> DiarizationSegmentDraft? {
        let start = max(window.contentStart, segment.startTime)
        let end = min(window.end, segment.endTime)
        guard end > start else { return nil }
        return DiarizationSegmentDraft(
            speakerID: segment.speakerID,
            startTime: start,
            endTime: end,
            confidence: segment.confidence
        )
    }
}

/// Ao unir clusters criados em janelas diferentes, um falso positivo mistura
/// interlocutores e é mais prejudicial que criar dois grupos para a mesma voz.
/// Por isso, a decisão exige similaridade alta e uma margem sobre a segunda
/// melhor alternativa; grupos ambíguos permanecem separados para revisão.
nonisolated enum DiarizationProfileMatchingPolicy {
    static let minimumSimilarity = 0.76
    static let minimumLead = 0.04

    static func shouldLink(
        similarity: Double,
        runnerUpSimilarity: Double?
    ) -> Bool {
        guard similarity >= minimumSimilarity else { return false }
        guard let runnerUpSimilarity else { return true }
        return similarity - runnerUpSimilarity >= minimumLead
    }
}

nonisolated struct DiarizationProfileMatch: Equatable, Sendable {
    let id: String
    let similarity: Double
    let runnerUpSimilarity: Double?
}

nonisolated struct DiarizationWindowCheckpoint: Codable, Sendable, Equatable {
    let index: Int
    let segments: [DiarizationSegmentDraft]
}

nonisolated struct DiarizationCheckpoint: Codable, Sendable, Equatable {
    // A versão 1 podia registrar uma janela que falhou como se estivesse
    // concluída, usando uma lista vazia de turns. Invalidamos esse checkpoint
    // para que uma nova tentativa nunca pule uma janela incompleta.
    // A versão 5 preserva respostas curtas, impede colapsar clusters distintos
    // da mesma janela e pondera perfis pela fala limpa observada.
    // A versão 6 exige uma ligação inequívoca também no sentido inverso:
    // o perfil antigo não pode estar disputado por duas vozes do lote atual.
    // A versão 7 usa o clustering corrigido do FluidAudio 0.15.6. Identidades
    // anteriores continuam legíveis, mas não são reutilizadas numa reanálise.
    static let currentVersion = 7

    let version: Int
    let audioDuration: TimeInterval
    let expectedSpeakerCount: Int?
    var windows: [DiarizationWindowCheckpoint]
    var speakerProfiles: [String: [Float]]
    var speakerProfileWeights: [String: Double]?
    var nextSpeakerIndex: Int

    init(audioDuration: TimeInterval, expectedSpeakerCount: Int?) {
        version = Self.currentVersion
        self.audioDuration = audioDuration
        self.expectedSpeakerCount = expectedSpeakerCount
        windows = []
        speakerProfiles = [:]
        speakerProfileWeights = [:]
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

    /// Resultados concluídos não mudam de identidade só porque uma versão
    /// nova foi instalada. A compatibilidade de retomada continua exclusiva
    /// da versão atual; leitura do resultado anterior é separada.
    func isReadable(audioDuration: TimeInterval, expectedSpeakerCount: Int?) -> Bool {
        (version == 4 || version == 5 || version == 6 || version == Self.currentVersion)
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
        // Um índice de cluster não prova identidade entre algoritmos. Evita
        // aplicar um nome manual de v4 a outra voz no mesmo índice de v5.
        let seed = "diarization-v\(DiarizationCheckpoint.currentVersion)|\(audio.url.lastPathComponent)|\(audio.duration)|\(index)"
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
            version: "0.15.6 • offline pyannote/WeSpeaker/VBx"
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
        let windows = DiarizationWindowingPolicy.chunks(for: audio.duration)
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
        if state.speakerProfileWeights == nil { state.speakerProfileWeights = [:] }

        let config = DiarizationSpeakerConstraintPolicy.configuration(expectedSpeakerCount: expectedSpeakerCount)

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
            } catch OfflineDiarizationError.noSpeechDetected {
                // O SDK também usa este caso quando não há fala limpa suficiente
                // para um embedding. Concluir a janela sem inventar identidade;
                // os demais erros continuam retomáveis e não viram janelas vazias.
                await materializer.remove(prepared)
                try Task.checkCancellation()
                state.windows.append(.init(index: window.index, segments: []))
                try await windowCompleted(state)
                await reporter.report(Double(state.windows.count) / Double(windows.count),
                    label: "Falantes • janela sem voz atribuível", force: true)
                continue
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
            // Um cluster só pode se ligar a perfis de janelas ANTERIORES.
            // Perfis criados nesta janela não são candidatos a outra voz dela.
            let previousProfiles = state.speakerProfiles.filter { (state.speakerProfileWeights?[$0.key] ?? 0) >= 1 }
            var embeddings: [String: [Float]] = [:]
            var weights: [String: Double] = [:]
            for localSpeaker in localSpeakers {
                let embedding = Self.normalized(result.speakerDatabase?[localSpeaker] ?? [])
                embeddings[localSpeaker] = embedding
                // A duração do cluster é usada como peso, sem considerar o
                // qualityScore uma probabilidade calibrada de identidade.
                let ownRanges = result.segments.filter { $0.speakerId == localSpeaker }.compactMap { segment -> (Double, Double)? in
                    let start = max(window.contentStart - window.audioStart, Double(segment.startTimeSeconds))
                    let end = min(window.duration, Double(segment.endTimeSeconds))
                    return end > start ? (start, end) : nil
                }
                let otherRanges = result.segments.filter { $0.speakerId != localSpeaker }.map {
                    (Double($0.startTimeSeconds), Double($0.endTimeSeconds))
                }
                let overlapped = ownRanges.flatMap { own in otherRanges.compactMap { other -> (Double, Double)? in
                    let start = max(own.0, other.0), end = min(own.1, other.1)
                    return end > start ? (start, end) : nil
                } }
                weights[localSpeaker] = max(0, SpeakerTurnAligner.unionDuration(ownRanges) - SpeakerTurnAligner.unionDuration(overlapped))
            }
            mapping = Self.linkProfiles(embeddings, cleanDurations: weights, previousProfiles: previousProfiles)
            for localSpeaker in localSpeakers {
                let embedding = embeddings[localSpeaker] ?? []
                let weight = weights[localSpeaker] ?? 0
                let globalID: UUID
                if let id = mapping[localSpeaker] {
                    globalID = id
                    let key = id.uuidString
                    let previousWeight = state.speakerProfileWeights?[key] ?? 0
                    state.speakerProfiles[key] = Self.weightedProfile(state.speakerProfiles[key] ?? [],
                        weight: previousWeight, adding: embedding, weight: weight)
                    state.speakerProfileWeights?[key] = previousWeight + weight
                } else {
                    globalID = DiarizationSpeakerIdentity.stableID(
                        audio: audio,
                        index: state.nextSpeakerIndex
                    )
                    state.nextSpeakerIndex += 1
                    state.speakerProfiles[globalID.uuidString] = embedding
                    state.speakerProfileWeights?[globalID.uuidString] = weight
                }
                mapping[localSpeaker] = globalID
            }

            let globalSegments = result.segments.compactMap {
                segment -> DiarizationSegmentDraft? in
                guard let speakerID = mapping[segment.speakerId] else { return nil }
                let absoluteSegment = DiarizationSegmentDraft(
                    speakerID: speakerID,
                    startTime: window.audioStart
                        + TimeInterval(segment.startTimeSeconds),
                    endTime: min(
                        audio.duration,
                        window.audioStart + TimeInterval(segment.endTimeSeconds)
                    ),
                    confidence: Double(segment.qualityScore)
                )
                return DiarizationWindowingPolicy.contentSegment(
                    from: absoluteSegment,
                    in: window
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

    nonisolated static func profileMatch(
        for embedding: [Float],
        profiles: [String: [Float]],
        excluding excludedProfiles: Set<String> = []
    ) -> DiarizationProfileMatch? {
        guard !embedding.isEmpty else { return nil }
        let candidates = profiles.compactMap { id, profile -> (id: String, similarity: Double)? in
            guard !excludedProfiles.contains(id), profile.count == embedding.count else {
                return nil
            }
            return (id, cosine(embedding, profile))
        }
        .sorted { $0.similarity > $1.similarity }
        guard let first = candidates.first else { return nil }
        return DiarizationProfileMatch(
            id: first.id,
            similarity: first.similarity,
            runnerUpSimilarity: candidates.dropFirst().first?.similarity
        )
    }

    /// Não usa perfis que o próprio lote acaba de criar. Se duas vozes do
    /// mesmo lote disputarem um perfil anterior, só a melhor ligação persiste.
    nonisolated static func linkProfiles(_ embeddings: [String: [Float]], cleanDurations: [String: Double],
        previousProfiles: [String: [Float]]) -> [String: UUID] {
        let eligible = embeddings.filter { local, embedding in
            let duration = cleanDurations[local] ?? 0
            return duration.isFinite && duration >= 1 && !normalized(embedding).isEmpty
        }
        let proposals = eligible.compactMap { local, embedding -> (local: String, match: DiarizationProfileMatch)? in
            guard let match = profileMatch(for: embedding, profiles: previousProfiles),
                  DiarizationProfileMatchingPolicy.shouldLink(similarity: match.similarity, runnerUpSimilarity: match.runnerUpSimilarity)
            else { return nil }
            return (local, match)
        }.sorted {
            $0.match.similarity == $1.match.similarity ? $0.local < $1.local : $0.match.similarity > $1.match.similarity
        }
        var mapping: [String: UUID] = [:]
        var claimed = Set<String>()
        for proposal in proposals where !claimed.contains(proposal.match.id) {
            // Considera TODOS os candidatos elegíveis no sentido inverso,
            // inclusive quem foi ambíguo entre dois perfis antigos. Escolher
            // arbitrariamente o primeiro de dois candidatos quase empatados
            // poderia levar o nome de uma pessoa para a voz de outra.
            guard let previous = previousProfiles[proposal.match.id],
                  let reverse = profileMatch(for: previous, profiles: eligible),
                  reverse.id == proposal.local,
                  DiarizationProfileMatchingPolicy.shouldLink(similarity: reverse.similarity,
                    runnerUpSimilarity: reverse.runnerUpSimilarity),
                  let id = UUID(uuidString: proposal.match.id) else { continue }
            mapping[proposal.local] = id
            claimed.insert(proposal.match.id)
        }
        return mapping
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

    nonisolated static func normalized(_ values: [Float]) -> [Float] {
        guard !values.isEmpty, values.allSatisfy(\.isFinite) else { return [] }
        let norm = sqrt(values.reduce(0.0) { $0 + Double($1) * Double($1) })
        guard norm.isFinite, norm > 0 else { return [] }
        return values.map { Float(Double($0) / norm) }
    }

    nonisolated static func weightedProfile(
        _ lhs: [Float], weight lhsWeight: Double,
        adding rhs: [Float], weight rhsWeight: Double
    ) -> [Float] {
        guard rhsWeight.isFinite, rhsWeight > 0 else { return lhs }
        guard lhsWeight.isFinite, lhsWeight > 0, lhs.count == rhs.count, !lhs.isEmpty else { return normalized(rhs) }
        let fraction = rhsWeight / (lhsWeight + rhsWeight)
        return normalized(zip(lhs, rhs).map { Float(Double($0) * (1 - fraction) + Double($1) * fraction) })
    }

}

nonisolated enum DiarizationPostProcessor {
    static let mergeGap: TimeInterval = 0.35

    static func smoothAndMerge(
        _ input: [DiarizationSegmentDraft]
    ) -> [DiarizationSegmentDraft] {
        // “Sim”, “não” e interrupções breves podem ser outra pessoa. A duração
        // sozinha nunca autoriza trocar a identidade devolvida pelo modelo.
        mergeConsecutive(input.sorted { $0.startTime < $1.startTime })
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
    static let minimumCoverage = 0.8
    static let maximumCompetingCoverage = 0.15

    static func speakerID(start: Double, end: Double, turns: [DiarizationSegmentDraft]) -> UUID? {
        let duration = end - start
        guard start.isFinite, end.isFinite, start >= 0, duration > 0 else { return nil }
        var intervals: [UUID: [(Double, Double)]] = [:]
        for turn in turns where turn.startTime.isFinite && turn.endTime.isFinite {
            let lower = max(start, turn.startTime)
            let upper = min(end, turn.endTime)
            if upper > lower { intervals[turn.speakerID, default: []].append((lower, upper)) }
        }
        let coverage: [(id: UUID, coverage: Double)] = intervals.map { entry in
            (id: entry.key, coverage: unionDuration(entry.value))
        }
        let candidates = coverage.sorted { left, right in
            if left.coverage == right.coverage { return left.id.uuidString < right.id.uuidString }
            return left.coverage > right.coverage
        }
        guard let best = candidates.first, best.coverage >= duration * minimumCoverage else { return nil }
        let competing = intervals.filter { $0.key != best.id }.flatMap(\.value)
        guard unionDuration(competing) <= duration * maximumCompetingCoverage else { return nil }
        return best.id
    }

    static func unionDuration(_ ranges: [(Double, Double)]) -> Double {
        var total = 0.0
        var upper = -Double.infinity
        for range in ranges.sorted(by: { $0.0 < $1.0 }) where range.0.isFinite && range.1.isFinite && range.1 > range.0 {
            total += max(0, range.1 - max(upper, range.0))
            upper = max(upper, range.1)
        }
        return total
    }

    static func uncoveredDuration(start: Double, end: Double, excluding ranges: [(Double, Double)]) -> Double {
        guard start.isFinite, end.isFinite, end > start else { return 0 }
        return max(0, end - start - unionDuration(ranges.compactMap { range in
            let lower = max(start, range.0), upper = min(end, range.1)
            return upper > lower ? (lower, upper) : nil
        }))
    }

    static func assign(
        transcriptSegments: [TranscriptSegmentDraft],
        diarizationSegments: [DiarizationSegmentDraft]
    ) -> [TranscriptSegmentDraft] {
        let turns = diarizationSegments.filter {
            $0.startTime.isFinite && $0.endTime.isFinite && $0.endTime > $0.startTime
        }.sorted { $0.startTime < $1.startTime }
        let indices = transcriptSegments.indices.filter {
            transcriptSegments[$0].startTime.isFinite && transcriptSegments[$0].endTime.isFinite
                && transcriptSegments[$0].startTime >= 0 && transcriptSegments[$0].endTime > transcriptSegments[$0].startTime
        }.sorted { transcriptSegments[$0].startTime < transcriptSegments[$1].startTime }
        var assigned = [UUID?](repeating: nil, count: transcriptSegments.count)
        var active: [DiarizationSegmentDraft] = []
        var next = 0
        for index in indices {
            let word = transcriptSegments[index]
            active.removeAll { $0.endTime <= word.startTime }
            while next < turns.count, turns[next].startTime < word.endTime {
                if turns[next].endTime > word.startTime { active.append(turns[next]) }
                next += 1
            }
            assigned[index] = speakerID(start: word.startTime, end: word.endTime, turns: active)
        }
        return transcriptSegments.enumerated().map { index, word in
            return TranscriptSegmentDraft(
                startTime: word.startTime,
                endTime: word.endTime,
                text: word.text,
                speakerID: assigned[index],
                confidence: word.confidence
            )
        }
    }
}
