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
            LockScreenRecordingView(state: context.state)
                .foregroundStyle(.white)
                .activityBackgroundTint(.black)
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    RecordingPhaseSymbol(phase: context.state.phase)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    RecordingElapsedText(state: context.state)
                        .monospacedDigit()
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        Label(phaseLabel(context.state.phase), systemImage: phaseSymbol(context.state.phase))
                            .foregroundStyle(context.state.phase == .recording ? .red : .orange)
                        Spacer()
                        Button(intent: StopRecordingLiveActivityIntent()) {
                            Label("Parar", systemImage: "stop.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                        .frame(minHeight: 44)
                        .accessibilityLabel("Parar e salvar gravação")
                    }
                    .font(.caption)
                }
            } compactLeading: {
                RecordingPhaseSymbol(phase: context.state.phase)
            } compactTrailing: {
                RecordingElapsedText(state: context.state)
                    .monospacedDigit()
            } minimal: {
                RecordingPhaseSymbol(phase: context.state.phase)
            }
        }
    }
}

#Preview("Gravação • estados", as: .content, using: PrometheusRecordingActivityAttributes(sessionID: UUID())) {
    PrometheusRecordingLiveActivity()
} contentStates: {
    PrometheusRecordingActivityAttributes.ContentState(phase: .recording, elapsed: 7_200, timerStart: .now.addingTimeInterval(-7_200))
    PrometheusRecordingActivityAttributes.ContentState(phase: .paused, elapsed: 7_200, timerStart: nil)
    PrometheusRecordingActivityAttributes.ContentState(phase: .interrupted, elapsed: 7_200, timerStart: nil)
}
