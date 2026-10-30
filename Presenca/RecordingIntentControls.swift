import Foundation

nonisolated enum RecordingIntentCommand: Sendable {
    case pause
    case resume
}

nonisolated enum RecordingIntentControlError: Error, LocalizedError, Equatable {
    case unavailable
    case noActiveRecording
    case waitingForPermission
    case finalizing
    case interrupted
    case needsRecovery
    case couldNotPause
    case couldNotResume

    var errorDescription: String? {
        switch self {
        case .unavailable:
            "Abra o Prometheus para controlar a gravação."
        case .noActiveRecording:
            "Não há uma gravação ativa. Retomar não inicia uma nova gravação."
        case .waitingForPermission:
            "Conclua a permissão do microfone no Prometheus antes de continuar."
        case .finalizing:
            "A gravação está sendo salva. Aguarde a conclusão no Prometheus."
        case .interrupted:
            "A gravação já está interrompida. Use Retomar gravação para continuar quando o microfone estiver disponível."
        case .needsRecovery:
            "A gravação precisa de atenção. Abra o Prometheus para verificar a recuperação do áudio."
        case .couldNotPause:
            "Não foi possível pausar. Confira o estado da gravação no Prometheus."
        case .couldNotResume:
            "Não foi possível retomar. Confira o microfone e o estado da gravação no Prometheus."
        }
    }
}

/// Roteia comandos para o gravador que já pertence ao processo do app.
/// Não recebe arquivos, não consulta a biblioteca e não oferece `start`:
/// retomar uma sessão ausente jamais pode criar outra gravação.
@MainActor
struct RecordingIntentControls {
    let state: () -> RecordingEngine.EngineState?
    let isFinalizing: () -> Bool
    let pause: () -> Void
    let resume: () -> Void

    func perform(_ command: RecordingIntentCommand) throws {
        guard let current = state() else { throw RecordingIntentControlError.unavailable }
        guard !isFinalizing() else { throw RecordingIntentControlError.finalizing }
        switch current {
        case .idle: throw RecordingIntentControlError.noActiveRecording
        case .requestingPermission: throw RecordingIntentControlError.waitingForPermission
        case .failed: throw RecordingIntentControlError.needsRecovery
        case .recording, .paused, .interrupted: break
        }

        // Tudo ocorre no MainActor, sem suspensão entre consultar o estado,
        // executar o comando e conferir o resultado. Repetições são idempotentes.
        switch command {
        case .pause:
            if current == .paused { return }
            guard current == .recording else { throw RecordingIntentControlError.interrupted }
            pause()
            guard state() == .paused else { throw RecordingIntentControlError.couldNotPause }
        case .resume:
            if current == .recording { return }
            resume()
            guard state() == .recording else { throw RecordingIntentControlError.couldNotResume }
        }
    }
}
