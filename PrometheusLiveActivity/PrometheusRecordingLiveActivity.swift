import ActivityKit
import SwiftUI
import WidgetKit

@main
struct PrometheusRecordingLiveActivityBundle: WidgetBundle {
    var body: some Widget {
        PrometheusRecordingLiveActivity()
    }
}

struct PrometheusRecordingLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: PrometheusRecordingActivityAttributes.self) { context in
            LockScreenRecordingView(context: context)
                .activityBackgroundTint(.black)
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: "record.circle.fill")
                        .foregroundStyle(.red)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    RecordingElapsedText(state: context.state)
                        .monospacedDigit()
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        Label(phaseLabel(context.state.phase), systemImage: "record.circle.fill")
                            .foregroundStyle(context.state.phase == .recording ? .red : .orange)
                        Spacer()
                        Button(intent: StopRecordingLiveActivityIntent()) {
                            Label("Parar", systemImage: "stop.fill")
                        }
                        .tint(.red)
                        .accessibilityLabel("Parar e salvar gravação")
                    }
                    .font(.caption)
                }
            } compactLeading: {
                Image(systemName: "record.circle.fill")
                    .foregroundStyle(.red)
            } compactTrailing: {
                RecordingElapsedText(state: context.state)
                    .monospacedDigit()
            } minimal: {
                Image(systemName: "record.circle.fill")
                    .foregroundStyle(.red)
            }
        }
    }
}

private struct LockScreenRecordingView: View {
    let context: ActivityViewContext<PrometheusRecordingActivityAttributes>

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: context.state.phase == .recording ? "record.circle.fill" : "pause.circle.fill")
                .font(.title2)
                .foregroundStyle(context.state.phase == .recording ? .red : .orange)

            Text(phaseLabel(context.state.phase))
                .font(.headline)

            Spacer()

            RecordingElapsedText(state: context.state)
                .font(.title3.weight(.semibold))
                .monospacedDigit()

            Button(intent: StopRecordingLiveActivityIntent()) {
                Label("Parar", systemImage: "stop.fill")
                    .labelStyle(.titleAndIcon)
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .accessibilityLabel("Parar e salvar gravação")
        }
        .padding(.horizontal)
    }
}

private struct RecordingElapsedText: View {
    let state: PrometheusRecordingActivityAttributes.ContentState

    var body: some View {
        if let timerStart = state.timerStart, state.phase == .recording {
            Text(timerStart, style: .timer)
        } else {
            Text(formattedElapsed(state.elapsed))
        }
    }
}

private func phaseLabel(_ phase: PrometheusRecordingActivityAttributes.Phase) -> String {
    switch phase {
    case .recording: "Gravando"
    case .paused: "Gravação pausada"
    case .interrupted: "Gravação interrompida"
    }
}

private func formattedElapsed(_ elapsed: TimeInterval) -> String {
    let total = Int(max(0, elapsed).rounded(.down))
    let hours = total / 3_600
    let minutes = (total % 3_600) / 60
    let seconds = total % 60
    if hours > 0 {
        return String(format: "%d:%02d:%02d", hours, minutes, seconds)
    }
    return String(format: "%02d:%02d", minutes, seconds)
}
