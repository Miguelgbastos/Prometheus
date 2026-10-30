import AppIntents
import Foundation

nonisolated enum MacRecordingCommand: Sendable { case start, pause, resume, stop }
nonisolated enum MacRecordingCommandError: LocalizedError {
    case unavailable, alreadyActive, noRecording, noPausedRecording, failed(String)
    var errorDescription: String? {
        switch self {
        case .unavailable: "Abra o Prometheus e aguarde a recuperação da biblioteca antes de executar a ação."
        case .alreadyActive: "Já existe uma gravação neste Mac. Use Pausar, Retomar ou Parar; nenhuma nova sessão foi criada."
        case .noRecording: "Não há uma gravação ativa para esta ação."
        case .noPausedRecording: "Não há uma gravação pausada para retomar. Nenhuma nova gravação foi iniciada."
        case .failed(let message): message
        }
    }
}

@MainActor enum MacRecordingIntentActions {
    static weak var recording: MacRecordingController?
    static var libraryReady: () -> Bool = { false }

    static func perform(_ command: MacRecordingCommand) async throws {
        guard let recording, libraryReady() else { throw MacRecordingCommandError.unavailable }
        switch command {
        case .start:
            guard recording.state == .idle else { throw MacRecordingCommandError.alreadyActive }
            await recording.start()
            guard recording.state == .recording else { throw MacRecordingCommandError.failed(recording.errorMessage ?? "Não foi possível iniciar o microfone.") }
        case .pause:
            guard recording.state == .recording else { throw MacRecordingCommandError.noRecording }
            recording.pause()
        case .resume:
            guard recording.state == .paused else { throw MacRecordingCommandError.noPausedRecording }
            recording.resume()
            guard recording.state == .recording else { throw MacRecordingCommandError.failed(recording.errorMessage ?? "Não foi possível retomar o microfone.") }
        case .stop:
            guard recording.hasSession, recording.state != .requestingPermission, recording.state != .saving else {
                throw MacRecordingCommandError.noRecording
            }
            guard await recording.stop() else { throw MacRecordingCommandError.failed(recording.errorMessage ?? "O áudio foi preservado para tentar salvar novamente.") }
        }
    }
}

struct MacStartRecordingIntent: AppIntent {
    static let title: LocalizedStringResource = "Iniciar gravação no Mac"
    static var supportedModes: IntentModes { .foreground(.immediate) }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }
    func perform() async throws -> some IntentResult {
        try await MacRecordingIntentActions.perform(.start)
        return .result()
    }
}
struct MacPauseRecordingIntent: AppIntent {
    static let title: LocalizedStringResource = "Pausar gravação no Mac"
    static var supportedModes: IntentModes { .foreground(.immediate) }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }
    func perform() async throws -> some IntentResult {
        try await MacRecordingIntentActions.perform(.pause)
        return .result()
    }
}
struct MacResumeRecordingIntent: AppIntent {
    static let title: LocalizedStringResource = "Retomar gravação no Mac"
    static var supportedModes: IntentModes { .foreground(.immediate) }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }
    func perform() async throws -> some IntentResult {
        try await MacRecordingIntentActions.perform(.resume)
        return .result()
    }
}
struct MacStopRecordingIntent: AppIntent {
    static let title: LocalizedStringResource = "Parar e salvar gravação no Mac"
    static var supportedModes: IntentModes { .foreground(.immediate) }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }
    func perform() async throws -> some IntentResult {
        try await MacRecordingIntentActions.perform(.stop)
        return .result()
    }
}
struct MacReviewMeetingSuggestionsIntent: AppIntent {
    static let title: LocalizedStringResource = "Revisar ações de reuniões no Mac"
    static var supportedModes: IntentModes { .foreground(.immediate) }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }
    func perform() async throws -> some IntentResult {
        await MeetingReviewNavigation.shared.request()
        return .result()
    }
}
struct MacRecordingShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: MacReviewMeetingSuggestionsIntent(), phrases: ["Revisar ações no \(.applicationName)"], shortTitle: "Revisar ações", systemImageName: "checklist")
        AppShortcut(intent: MacStartRecordingIntent(), phrases: ["Iniciar gravação no \(.applicationName)"], shortTitle: "Iniciar gravação", systemImageName: "record.circle")
        AppShortcut(intent: MacPauseRecordingIntent(), phrases: ["Pausar gravação no \(.applicationName)"], shortTitle: "Pausar gravação", systemImageName: "pause.fill")
        AppShortcut(intent: MacResumeRecordingIntent(), phrases: ["Retomar gravação no \(.applicationName)"], shortTitle: "Retomar gravação", systemImageName: "play.fill")
        AppShortcut(intent: MacStopRecordingIntent(), phrases: ["Salvar gravação no \(.applicationName)"], shortTitle: "Parar e salvar", systemImageName: "stop.fill")
    }
}
