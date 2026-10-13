@preconcurrency import ActivityKit
import Foundation

/// Mantém uma única Live Activity por gravação. O tempo na tela bloqueada é
/// renderizado pelo sistema a partir de `timerStart`, sem despertar o app a
/// cada segundo e sem mover dados de áudio para fora do aparelho.
@MainActor
final class RecordingLiveActivityController {
    private var activity: Activity<PrometheusRecordingActivityAttributes>?
    private var sessionID: UUID?

    func begin() {
        guard ActivityAuthorizationInfo().areActivitiesEnabled, activity == nil else { return }

        let id = UUID()
        let attributes = PrometheusRecordingActivityAttributes(sessionID: id)
        let content = content(phase: .recording, elapsed: 0)

        do {
            activity = try Activity.request(
                attributes: attributes,
                content: content,
                pushType: nil
            )
            sessionID = id
        } catch {
            // A gravação não depende da Live Activity. Falhar ao mostrá-la não
            // pode bloquear o microfone nem a preservação do áudio local.
            activity = nil
            sessionID = nil
        }
    }

    func updateRecording(elapsed: TimeInterval) {
        update(phase: .recording, elapsed: elapsed)
    }

    func pause(elapsed: TimeInterval) {
        update(phase: .paused, elapsed: elapsed)
    }

    func interrupt(elapsed: TimeInterval) {
        update(phase: .interrupted, elapsed: elapsed)
    }

    func finish(elapsed: TimeInterval) {
        guard let activity else { return }
        let finalContent = content(phase: .paused, elapsed: elapsed)
        Task { @MainActor in
            await activity.end(finalContent, dismissalPolicy: .immediate)
        }
        self.activity = nil
        sessionID = nil
    }

    private func update(phase: PrometheusRecordingActivityAttributes.Phase, elapsed: TimeInterval) {
        guard let activity else { return }
        let content = content(phase: phase, elapsed: elapsed)
        Task { @MainActor in
            await activity.update(content)
        }
    }

    private func content(
        phase: PrometheusRecordingActivityAttributes.Phase,
        elapsed: TimeInterval
    ) -> ActivityContent<PrometheusRecordingActivityAttributes.ContentState> {
        let normalizedElapsed = max(0, elapsed)
        return ActivityContent(
            state: .init(
                phase: phase,
                elapsed: normalizedElapsed,
                timerStart: phase == .recording ? Date().addingTimeInterval(-normalizedElapsed) : nil
            ),
            staleDate: nil
        )
    }
}
