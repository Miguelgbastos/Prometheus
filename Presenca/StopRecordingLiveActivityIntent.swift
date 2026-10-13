import AppIntents
import Foundation

/// Uma Live Activity interativa executa `LiveActivityIntent` no processo do
/// app. Enquanto uma captura está ativa, o `RecordingEngine` permanece vivo
/// pelo modo de áudio em segundo plano e recebe esta solicitação sem abrir o
/// Prometheus ou exigir que a pessoa desbloqueie o iPhone.
@MainActor
enum RecordingLiveActivityActions {
    private static var stopRecording: (() -> Void)?

    static func installStopRecordingHandler(_ handler: @escaping () -> Void) {
        stopRecording = handler
    }

    static func requestStopRecording() {
        stopRecording?()
    }
}

struct StopRecordingLiveActivityIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Parar gravação"
    static let description = IntentDescription("Encerra e salva a gravação atual do Prometheus.")
    static var openAppWhenRun: Bool { false }

    func perform() async throws -> some IntentResult {
        await MainActor.run {
            RecordingLiveActivityActions.requestStopRecording()
        }
        return .result()
    }
}
