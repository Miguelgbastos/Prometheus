import AVFAudio
@preconcurrency import Foundation

/// Decide como preservar a gravação quando o iOS altera a rota de entrada.
///
/// Uma troca de AirPods para o microfone interno pode continuar sem perda.
/// Já uma rota sem entrada não pode permanecer gravando, pois isso poderia
/// gerar um trecho silencioso que pareceria válido para o usuário.
nonisolated enum AudioRouteRecoveryPolicy {
    enum Decision: Equatable, Sendable {
        case continueRecording
        case pauseAndAwaitInput
    }

    static func decision(inputWasRemoved: Bool, inputIsAvailable: Bool) -> Decision {
        inputWasRemoved && !inputIsAvailable ? .pauseAndAwaitInput : .continueRecording
    }
}

/// Observa a sessão; não abre, fecha nem altera arquivos de captura.
/// Validado contra o SDK iOS 27 atual. Essas APIs devem ser revalidadas antes
/// de uma release de produção por ainda estarem em evolução no SDK.
@MainActor
final class AudioSessionInterruptionController {
    enum Event: Sendable {
        case becameInactive
        case resumeRecommended
        case doNotResume
        case routeChanged(reason: String, inputWasRemoved: Bool, inputIsAvailable: Bool)
        case mediaServicesReset
    }

    var onEvent: ((Event) -> Void)?
    private let center: NotificationCenter
    private let session: AVAudioSession
    private var observers: [NSObjectProtocol] = []

    init(center: NotificationCenter = .default, session: AVAudioSession = .sharedInstance()) {
        self.center = center
        self.session = session
    }

    func start() {
        guard observers.isEmpty else { return }
        // Mantém a sessão observada fora dos closures fracos. Assim, o
        // controlador não forma ciclo de retenção com o NotificationCenter.
        let observedSession = session
        observers = [
            center.addObserver(forName: AVAudioSession.didBecomeInactiveNotification, object: observedSession, queue: .main) { [weak self] notification in
                // Esta notificação também ocorre quando o próprio app troca
                // categoria ou desativa a sessão após reproduzir um áudio. Não
                // é uma interrupção da gravação. Reagimos apenas quando o
                // sistema realmente retirou a sessão de áudio do app.
                guard let context = notification.userInfo?[AVAudioSession.deactivationContextKey] as? AVAudioSession.DeactivationContext,
                      context.source == .system else { return }
                Task { @MainActor in self?.onEvent?(.becameInactive) }
            },
            center.addObserver(forName: AVAudioSession.resumptionRecommendationNotification, object: observedSession, queue: .main) { [weak self] notification in
                let event: Event?
                if let context = notification.userInfo?[AVAudioSession.resumptionContextKey] as? AVAudioSession.ResumptionContext {
                    event = context.recommendation == .shouldResume ? .resumeRecommended : .doNotResume
                } else {
                    event = nil
                }
                Task { @MainActor in
                    if let event { self?.onEvent?(event) }
                }
            },
            center.addObserver(forName: AVAudioSession.routeChangeNotification, object: observedSession, queue: .main) { [weak self] notification in
                let event: Event?
                if let rawValue = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt {
                    let reason = AVAudioSession.RouteChangeReason(rawValue: rawValue)
                    event = .routeChanged(
                        reason: Self.routeChangeName(for: reason, rawValue: rawValue),
                        inputWasRemoved: reason == .oldDeviceUnavailable,
                        inputIsAvailable: observedSession.isInputAvailable && !observedSession.currentRoute.inputs.isEmpty
                    )
                } else {
                    event = nil
                }
                Task { @MainActor in
                    if let event { self?.onEvent?(event) }
                }
            },
            center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: observedSession, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.onEvent?(.mediaServicesReset) }
            }
        ]
    }

    nonisolated private static func routeChangeName(
        for reason: AVAudioSession.RouteChangeReason?,
        rawValue: UInt
    ) -> String {
        switch reason {
        case .unknown: "desconhecida"
        case .newDeviceAvailable: "novo dispositivo disponível"
        case .oldDeviceUnavailable: "dispositivo anterior removido"
        case .categoryChange: "categoria de áudio alterada"
        case .override: "rota substituída"
        case .wakeFromSleep: "retorno do repouso"
        case .noSuitableRouteForCategory: "sem rota adequada para a categoria"
        case .routeConfigurationChange: "configuração de rota alterada"
        case nil: "motivo de rota \(rawValue)"
        @unknown default: "motivo de rota \(rawValue)"
        }
    }

    func stop() {
        observers.forEach(center.removeObserver)
        observers.removeAll()
    }
}
