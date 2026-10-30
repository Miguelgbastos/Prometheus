import Foundation

nonisolated enum ProcessingFeedbackPolicy {
    static func accepts(recordingID: UUID, generation: UUID, liveRecordingID: UUID?,
                        currentGeneration: UUID, isActive: Bool) -> Bool {
        isActive && liveRecordingID == recordingID && generation == currentGeneration
    }
}

/// Progresso de UMA etapa, nunca estimativa de duração do pipeline inteiro.
nonisolated struct ProcessingStepProgress: Equatable, Sendable {
    enum Stage: String, Sendable {
        case preparing = "Preparando processamento local"
        case transcription = "Transcrevendo áudio"
        case speakers = "Identificando falantes"
    }
    let stage: Stage
    let fraction: Double?

    init(stage: Stage = .preparing, fraction: Double? = nil) {
        self.stage = stage
        // Falantes e preparação não oferecem um percentual de tempo exato.
        self.fraction = stage == .transcription ? fraction.flatMap { $0.isFinite ? min(max($0, 0), 1) : nil } : nil
    }

    func speechProgress(_ value: Double) -> Self {
        guard stage == .transcription else { return self }
        let next = Self(stage: .transcription, fraction: value)
        guard let value = next.fraction else { return next }
        return .init(stage: .transcription, fraction: max(stage == .transcription ? fraction ?? 0 : 0, value))
    }

    var explanation: String {
        switch stage {
        case .preparing: "Preparando áudio e recursos locais. Ainda não há percentual disponível."
        case .transcription: fraction == nil
            ? "Aguardando uma atualização válida do reconhecedor. O progresso salvo permanece preservado."
            : "A barra indica a posição de áudio analisada nesta etapa, não o tempo restante."
        case .speakers: "Os trechos já concluídos ficam salvos. Esta etapa não fornece percentual exato."
        }
    }
}
