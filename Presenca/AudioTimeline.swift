import Foundation

/// Configuração deliberadamente independente do writer. O benchmark decide
/// depois entre 2, 5 ou 10 minutos; o padrão atual é 5 minutos.
nonisolated struct RecordingConfiguration: Sendable, Equatable {
    let segmentDuration: Duration

    static let `default` = RecordingConfiguration(segmentDuration: .seconds(5 * 60))

    var durationSeconds: Double {
        let components = segmentDuration.components
        return Double(components.seconds) + Double(components.attoseconds) / 1_000_000_000_000_000_000
    }

    func targetFrameCount(sampleRate: Double) -> Int64 {
        max(1, Int64((durationSeconds * sampleRate).rounded(.down)))
    }
}

/// Um segmento só é definitivo após o arquivo temporário ter sido fechado e
/// promovido atomicamente para o seu nome final. O estado é metadado de
/// recovery, nunca uma autorização para ignorar o arquivo em disco.
nonisolated enum AudioSegmentState: String, Sendable, Codable, Equatable {
    case writing
    case finalized
    case recovered
    case corrupt
}

/// Registro observável de uma interrupção. Não determina quais arquivos são
/// válidos — essa decisão sempre vem do scanner do filesystem — mas preserva o
/// contexto operacional do benchmark e da recuperação.
nonisolated struct AudioInterruption: Sendable, Codable, Equatable, Identifiable {
    let id: UUID
    let occurredAt: Date
    let reason: String
    let previousSegmentSequence: Int?
    let recoveryAttempted: Bool
    let recovered: Bool

    init(
        id: UUID = UUID(),
        occurredAt: Date = .now,
        reason: String,
        previousSegmentSequence: Int?,
        recoveryAttempted: Bool,
        recovered: Bool
    ) {
        self.id = id
        self.occurredAt = occurredAt
        self.reason = reason
        self.previousSegmentSequence = previousSegmentSequence
        self.recoveryAttempted = recoveryAttempted
        self.recovered = recovered
    }
}

nonisolated struct AudioSegment: Sendable, Codable, Equatable, Identifiable {
    let sequence: Int
    let fileName: String
    /// Índices inclusivos na timeline de amostras global da sessão.
    let firstSample: Int64
    let lastSample: Int64
    let state: AudioSegmentState
    let fileSize: Int64?
    let checksum: String?

    var id: Int { sequence }
    var frameCount: Int64 { max(0, lastSample - firstSample + 1) }

    init(
        sequence: Int,
        fileName: String,
        firstSample: Int64,
        lastSample: Int64,
        state: AudioSegmentState = .finalized,
        fileSize: Int64? = nil,
        checksum: String? = nil
    ) throws {
        guard sequence > 0, firstSample >= 0, lastSample >= firstSample else {
            throw TimelineGapError.invalidSegment(sequence: sequence, firstSample: firstSample, lastSample: lastSample)
        }
        self.sequence = sequence
        self.fileName = fileName
        self.firstSample = firstSample
        self.lastSample = lastSample
        self.state = state
        self.fileSize = fileSize
        self.checksum = checksum
    }

    private enum CodingKeys: String, CodingKey {
        case sequence, fileName, firstSample, lastSample, state, fileSize, checksum
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            sequence: container.decode(Int.self, forKey: .sequence),
            fileName: container.decode(String.self, forKey: .fileName),
            firstSample: container.decode(Int64.self, forKey: .firstSample),
            lastSample: container.decode(Int64.self, forKey: .lastSample),
            state: try container.decodeIfPresent(AudioSegmentState.self, forKey: .state) ?? .finalized,
            fileSize: try container.decodeIfPresent(Int64.self, forKey: .fileSize),
            checksum: try container.decodeIfPresent(String.self, forKey: .checksum)
        )
    }
}

nonisolated enum TimelineGapError: LocalizedError, Equatable {
    case invalidSegment(sequence: Int, firstSample: Int64, lastSample: Int64)
    case unexpectedFirstSample(expected: Int64, actual: Int64, sequence: Int)
    case unexpectedSequence(expected: Int, actual: Int)

    var errorDescription: String? {
        switch self {
        case let .invalidSegment(sequence, firstSample, lastSample):
            "Segmento \(sequence) inválido: \(firstSample)...\(lastSample)."
        case let .unexpectedFirstSample(expected, actual, sequence):
            "Gap na timeline antes do segmento \(sequence): esperado \(expected), recebido \(actual)."
        case let .unexpectedSequence(expected, actual):
            "Sequência de segmento inválida: esperado \(expected), recebido \(actual)."
        }
    }
}

/// A autoridade temporal da captura. Nunca usa relógio de parede para provar
/// continuidade entre segmentos.
nonisolated struct AudioTimeline: Sendable, Codable, Equatable {
    let sampleRate: Double
    private(set) var segments: [AudioSegment]
    let interruptions: [AudioInterruption]

    init(sampleRate: Double, segments: [AudioSegment] = [], interruptions: [AudioInterruption] = []) throws {
        guard sampleRate > 0 else { throw TimelineGapError.invalidSegment(sequence: 0, firstSample: 0, lastSample: -1) }
        self.sampleRate = sampleRate
        self.segments = []
        self.interruptions = interruptions
        for segment in segments.sorted(by: { $0.sequence < $1.sequence }) {
            try append(segment)
        }
    }

    var globalSampleCount: Int64 { segments.last.map { $0.lastSample + 1 } ?? 0 }
    var duration: TimeInterval { Double(globalSampleCount) / sampleRate }

    mutating func append(_ segment: AudioSegment) throws {
        let expectedSequence = (segments.last?.sequence ?? 0) + 1
        guard segment.sequence == expectedSequence else {
            throw TimelineGapError.unexpectedSequence(expected: expectedSequence, actual: segment.sequence)
        }
        let expectedFirstSample = segments.last.map { $0.lastSample + 1 } ?? 0
        guard segment.firstSample == expectedFirstSample else {
            throw TimelineGapError.unexpectedFirstSample(expected: expectedFirstSample, actual: segment.firstSample, sequence: segment.sequence)
        }
        segments.append(segment)
    }
}
