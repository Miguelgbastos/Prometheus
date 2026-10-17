import AppIntents
import Foundation

/// Liga um App Intent ao único `RecordingEngine` que pertence ao processo do
/// aplicativo. O intent pede execução em primeiro plano: gravar áudio não é
/// uma ação que o Prometheus deve iniciar silenciosamente em segundo plano.
@MainActor
enum RecordingAppIntentActions {
    private static var startRecording: (() async -> Void)?

    static func installStartRecordingHandler(_ handler: @escaping () async -> Void) {
        startRecording = handler
    }

    static func requestStartRecording() async {
        await startRecording?()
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

    func perform() async throws -> some IntentResult {
        await RecordingAppIntentActions.requestStartRecording()
        return .result()
    }
}

/// Atalhos estáticos, deliberadamente restritos a uma ação sem dados privados.
/// Reuniões e transcrições não viram App Entities nem entradas de Spotlight sem
/// uma decisão explícita de privacidade do produto.
struct PrometheusAppShortcuts: AppShortcutsProvider {
    static var shortcutTileColor: ShortcutTileColor { .blue }

    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartRecordingAppIntent(),
            phrases: [
                "Iniciar gravação no \(.applicationName)",
                "Começar uma gravação no \(.applicationName)"
            ],
            shortTitle: "Iniciar gravação",
            systemImageName: "record.circle"
        )
    }
}
