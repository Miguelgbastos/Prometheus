@preconcurrency import ActivityKit
import Foundation

/// Mantém uma única Live Activity por gravação. O tempo na tela bloqueada é
/// renderizado pelo sistema a partir de `timerStart`, sem despertar o app a
/// cada segundo e sem mover dados de áudio para fora do aparelho.
@MainActor
final class RecordingLiveActivityController {
    private var activity: Activity<PrometheusRecordingActivityAttributes>?
    private var sessionID: UUID?
    private var beginTask: Task<Void, Never>?

    func begin(sessionID: UUID) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled, activity == nil, beginTask == nil else { return }

        let existingActivities = Activity<PrometheusRecordingActivityAttributes>.activities
        if let existing = existingActivities.first(where: { $0.attributes.sessionID == sessionID }) {
            activity = existing
            self.sessionID = sessionID
            update(phase: .recording, elapsed: 0)
            return
        }

        // Um controller novo pode encontrar uma Live Activity de um processo
        // que já terminou. Primeiro a encerramos; só então criamos a atividade
        // da captura atual, evitando duas atividades para o mesmo app.
        beginTask = Task { @MainActor [weak self] in
            for orphan in existingActivities {
                await orphan.end(nil, dismissalPolicy: .immediate)
            }
            guard !Task.isCancelled, let self else { return }
            self.beginTask = nil
            self.requestActivity(sessionID: sessionID)
        }
    }

    func reconcileOrphanedActivities() {
        guard activity == nil else { return }
        let orphaned = Activity<PrometheusRecordingActivityAttributes>.activities
        guard !orphaned.isEmpty else { return }
        Task { @MainActor in
            for orphan in orphaned {
                await orphan.end(nil, dismissalPolicy: .immediate)
            }
        }
    }

    private func requestActivity(sessionID: UUID) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled, activity == nil else { return }
        let attributes = PrometheusRecordingActivityAttributes(sessionID: sessionID)
        let content = content(phase: .recording, elapsed: 0)

        do {
            activity = try Activity.request(
                attributes: attributes,
                content: content,
                pushType: nil
            )
            self.sessionID = sessionID
        } catch {
            // A gravação não depende da Live Activity. Falhar ao mostrá-la não
            // pode bloquear o microfone nem a preservação do áudio local.
            activity = nil
            self.sessionID = nil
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
        beginTask?.cancel()
        beginTask = nil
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
