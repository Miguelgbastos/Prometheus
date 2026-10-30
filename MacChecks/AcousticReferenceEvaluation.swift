import Foundation

/// Harness de avaliação, nunca carregado pelo aplicativo. Os IDs são rótulos
/// opacos fornecidos por quem conferiu a amostra; não tenta identificar pessoas.
nonisolated struct AcousticReferenceInterval: Codable, Sendable, Equatable {
    let speakerID: String
    let start: Double
    let end: Double
}

nonisolated struct AcousticReferenceCase: Codable, Sendable {
    let caseID: String
    let durationSeconds: Double
    let reference: [AcousticReferenceInterval]
    let predicted: [AcousticReferenceInterval]
    let predictedToReference: [String: String]
    let expected: [String: Double]
}

/// Partição de TEMPO de fala com exatamente um locutor de referência. Não é
/// DER: exclui silêncio e fala simultânea de referência, não usa collar, nem
/// otimiza a permutação dos locutores. A correspondência é explícita.
nonisolated struct AcousticReferenceReport: Codable, Sendable, Equatable {
    var schemaVersion = 1
    var metric = "single-speaker temporal attribution; not DER"
    var mappingPolicy = "explicit; missing or unknown reference label is abstention"
    var boundaryToleranceSeconds = 0.0
    let durationSeconds: Double
    let referenceSpeakerCount: Int
    let predictedSpeakerCount: Int
    var referenceSingleSpeakerSeconds = 0.0
    var referenceOverlapExcludedSeconds = 0.0
    var noReferenceSpeechExcludedSeconds = 0.0
    var correctSeconds = 0.0
    var confusionSeconds = 0.0
    var unassignedSeconds = 0.0
    /// Subconjunto de unassignedSeconds, não somar novamente ao denominador.
    var unknownMappingSeconds = 0.0
    /// Ambiguidade da previsão: múltiplos grupos conhecidos ativos. Categoria
    /// exclusiva; a ausência de mapping tem precedência e conta como abstenção.
    var predictedOverlapSeconds = 0.0

    var correctFraction: Double? {
        referenceSingleSpeakerSeconds > 0 ? correctSeconds / referenceSingleSpeakerSeconds : nil
    }
}

nonisolated enum AcousticReferenceEvaluation {
    enum EvaluationError: Error { case invalidInput, invalidPartition }
    private struct Change { let speakerID: String; let delta: Int; let isReference: Bool }

    static func evaluate(duration: Double, reference: [AcousticReferenceInterval], predicted: [AcousticReferenceInterval],
        predictedToReference mapping: [String: String]) throws -> AcousticReferenceReport {
        guard duration.isFinite, duration > 0, duration <= 604_800,
              reference.count <= 100_000, predicted.count <= 100_000,
              (reference + predicted).allSatisfy({
                  !$0.speakerID.isEmpty && $0.speakerID.count <= 128
                    && $0.start.isFinite && $0.end.isFinite && $0.start >= 0 && $0.end > $0.start && $0.end <= duration
              }) else { throw EvaluationError.invalidInput }
        let referenceIDs = Set(reference.map(\.speakerID))
        var changes: [Double: [Change]] = [0: [], duration: []]
        for (intervals, isReference) in [(reference, true), (predicted, false)] {
            for interval in intervals {
                changes[interval.start, default: []].append(.init(speakerID: interval.speakerID, delta: 1, isReference: isReference))
                changes[interval.end, default: []].append(.init(speakerID: interval.speakerID, delta: -1, isReference: isReference))
            }
        }
        let boundaries = changes.keys.sorted()
        var referenceActive: [String: Int] = [:]
        var predictedActive: [String: Int] = [:]
        var report = AcousticReferenceReport(durationSeconds: duration, referenceSpeakerCount: referenceIDs.count,
            predictedSpeakerCount: Set(predicted.map(\.speakerID)).count)
        for index in boundaries.indices.dropLast() {
            let start = boundaries[index]
            for change in changes[start] ?? [] {
                if change.isReference { referenceActive[change.speakerID, default: 0] += change.delta }
                else { predictedActive[change.speakerID, default: 0] += change.delta }
            }
            let elapsed = boundaries[index + 1] - start
            guard elapsed > 0 else { continue }
            let actual = referenceActive.filter { $0.value > 0 }.map(\.key)
            let observed = predictedActive.filter { $0.value > 0 }.map(\.key)
            if actual.isEmpty {
                report.noReferenceSpeechExcludedSeconds += elapsed
            } else if actual.count > 1 {
                report.referenceOverlapExcludedSeconds += elapsed
            } else {
                report.referenceSingleSpeakerSeconds += elapsed
                if observed.isEmpty {
                    report.unassignedSeconds += elapsed
                } else if observed.contains(where: { mapping[$0].map { !referenceIDs.contains($0) } ?? true }) {
                    report.unassignedSeconds += elapsed
                    report.unknownMappingSeconds += elapsed
                } else if observed.count > 1 {
                    report.predictedOverlapSeconds += elapsed
                } else if mapping[observed[0]] == actual[0] {
                    report.correctSeconds += elapsed
                } else {
                    report.confusionSeconds += elapsed
                }
            }
        }
        let accounted = report.correctSeconds + report.confusionSeconds + report.unassignedSeconds + report.predictedOverlapSeconds
        let timeline = report.referenceSingleSpeakerSeconds + report.referenceOverlapExcludedSeconds + report.noReferenceSpeechExcludedSeconds
        guard abs(accounted - report.referenceSingleSpeakerSeconds) <= 0.000_001,
              abs(timeline - duration) <= 0.000_001 else { throw EvaluationError.invalidPartition }
        return report
    }

    /// Saída agregada: nenhum intervalo, rótulo de voz, texto ou áudio entra
    /// no JSON do relatório. Fixtures e mapping permanecem separados/localmente.
    static func encoded(_ report: AcousticReferenceReport) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(report)
    }
}
