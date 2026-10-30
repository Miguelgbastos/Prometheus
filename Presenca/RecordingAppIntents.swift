import AppIntents
import Foundation

/// Liga um App Intent ao único `RecordingEngine` que pertence ao processo do
/// aplicativo. O intent pede execução em primeiro plano: gravar áudio não é
/// uma ação que o Prometheus deve iniciar silenciosamente em segundo plano.
@MainActor
enum RecordingAppIntentActions {
    private static var startRecording: (() async -> Void)?
    private static var controls: RecordingIntentControls?

    static func installStartRecordingHandler(_ handler: @escaping () async -> Void) {
        startRecording = handler
    }

    static func requestStartRecording() async {
        await startRecording?()
    }

    static func installControls(_ value: RecordingIntentControls) {
        controls = value
    }

    static func requestControl(_ command: RecordingIntentCommand) throws {
        guard let controls else { throw RecordingIntentControlError.unavailable }
        try controls.perform(command)
    }
}

/// Disponibiliza o início de uma gravação local para Siri e Atalhos. Não
/// recebe nem expõe título, áudio, transcrição ou qualquer item da biblioteca.
struct StartRecordingAppIntent: AppIntent {
    static let title: LocalizedStringResource = "Iniciar gravação"
    static let description = IntentDescription(
        "Abre o Prometheus e inicia uma gravação local neste iPhone."
    )
    static var supportedModes: IntentModes { .foreground(.immediate) }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }

    func perform() async throws -> some IntentResult {
        await RecordingAppIntentActions.requestStartRecording()
        return .result()
    }
}

struct PauseRecordingAppIntent: AppIntent {
    static let title: LocalizedStringResource = "Pausar gravação"
    static let description = IntentDescription("Pausa a gravação em andamento no Prometheus, sem encerrar ou criar outra sessão.")
    static var supportedModes: IntentModes { .foreground(.immediate) }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await RecordingAppIntentActions.requestControl(.pause)
        return .result(dialog: "Gravação pausada.")
    }
}

struct ResumeRecordingAppIntent: AppIntent {
    static let title: LocalizedStringResource = "Retomar gravação"
    static let description = IntentDescription("Retoma a mesma gravação pausada ou interrompida. Não inicia outra gravação.")
    static var supportedModes: IntentModes { .foreground(.immediate) }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await RecordingAppIntentActions.requestControl(.resume)
        return .result(dialog: "Gravação em andamento.")
    }
}

struct ReviewMeetingSuggestionsIntent: AppIntent {
    static let title: LocalizedStringResource = "Revisar ações de reuniões"
    static let description = IntentDescription("Abre a reunião mais recente para revisar sugestões. Não cria tarefas ou eventos automaticamente.")
    static var supportedModes: IntentModes { .foreground(.immediate) }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }
    func perform() async throws -> some IntentResult {
        await MeetingReviewNavigation.shared.request()
        return .result()
    }
}

/// Atalhos estáticos, deliberadamente restritos a uma ação sem dados privados.
/// Reuniões e transcrições não viram App Entities nem entradas de Spotlight sem
/// uma decisão explícita de privacidade do produto.
struct PrometheusAppShortcuts: AppShortcutsProvider {
    static var shortcutTileColor: ShortcutTileColor { .blue }

    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: ReviewMeetingSuggestionsIntent(), phrases: ["Revisar ações no \(.applicationName)"],
            shortTitle: "Revisar ações", systemImageName: "checklist")
        AppShortcut(
            intent: StartRecordingAppIntent(),
            phrases: [
                "Iniciar gravação no \(.applicationName)",
                "Começar uma gravação no \(.applicationName)"
            ],
            shortTitle: "Iniciar gravação",
            systemImageName: "record.circle"
        )
        AppShortcut(
            intent: PauseRecordingAppIntent(),
            phrases: ["Pausar gravação no \(.applicationName)"],
            shortTitle: "Pausar gravação",
            systemImageName: "pause.fill"
        )
        AppShortcut(
            intent: ResumeRecordingAppIntent(),
            phrases: ["Retomar gravação no \(.applicationName)"],
            shortTitle: "Retomar gravação",
            systemImageName: "play.fill"
        )
    }
}
