import SwiftUI
import AppIntents

/// Compartilhado pelo widget e pelos testes de layout. Não cria atividades,
/// gravações nem pedidos de processamento ao renderizar.
struct LockScreenRecordingView: View {
    let state: PrometheusRecordingActivityAttributes.ContentState

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                status.fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 12)
                timer
                stopButton(iconOnly: false)
            }
            VStack(alignment: .leading, spacing: 12) {
                status
                ViewThatFits(in: .horizontal) {
                    controls(iconOnly: false)
                    controls(iconOnly: true)
                }
            }
        }
        .padding(14)
        // O sistema pode cortar atividades acima de 160 pt. Este conteúdo
        // compacto cresce até o primeiro tamanho acessível; VoiceOver mantém
        // os rótulos completos, inclusive na alternativa só com símbolo.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    private var status: some View {
        Label {
            Text(shortPhaseLabel).font(.headline).lineLimit(1).minimumScaleFactor(0.8)
        } icon: {
            RecordingPhaseSymbol(phase: state.phase).font(.title2).accessibilityHidden(true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(phaseLabel(state.phase))
    }

    private var shortPhaseLabel: String {
        switch state.phase {
        case .recording: "Gravando"
        case .paused: "Pausada"
        case .interrupted: "Interrompida"
        }
    }

    private var timer: some View {
        RecordingElapsedText(state: state)
            .font(.title3.weight(.semibold)).monospacedDigit().fixedSize()
    }

    private func controls(iconOnly: Bool) -> some View {
        HStack(spacing: 16) {
            timer
            Spacer(minLength: 8)
            stopButton(iconOnly: iconOnly)
        }
    }

    private func stopButton(iconOnly: Bool) -> some View {
        Button(intent: StopRecordingLiveActivityIntent()) {
            if iconOnly {
                Image(systemName: "stop.fill")
            } else {
                Label("Parar", systemImage: "stop.fill")
                    .labelStyle(.titleAndIcon)
            }
        }
        .buttonStyle(.borderedProminent).controlSize(.large).tint(.red)
        .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle()).fixedSize()
        .accessibilityLabel("Parar e salvar gravação")
    }
}

struct RecordingPhaseSymbol: View {
    let phase: PrometheusRecordingActivityAttributes.Phase
    var body: some View {
        Image(systemName: phaseSymbol(phase))
            .foregroundStyle(phase == .recording ? .red : .orange)
            .accessibilityLabel(phaseLabel(phase))
    }
}

struct RecordingElapsedText: View {
    let state: PrometheusRecordingActivityAttributes.ContentState
    var body: some View {
        if let timerStart = state.timerStart, state.phase == .recording {
            Text(timerStart, style: .timer)
                .accessibilityLabel("Tempo de gravação")
                .accessibilityValue(Text(timerStart, style: .timer))
        } else {
            Text(formattedElapsed(state.elapsed))
                .accessibilityLabel("Tempo de gravação")
                .accessibilityValue(formattedElapsed(state.elapsed))
        }
    }
}

func phaseSymbol(_ phase: PrometheusRecordingActivityAttributes.Phase) -> String {
    switch phase {
    case .recording: "record.circle.fill"
    case .paused: "pause.circle.fill"
    case .interrupted: "exclamationmark.circle.fill"
    }
}

func phaseLabel(_ phase: PrometheusRecordingActivityAttributes.Phase) -> String {
    switch phase {
    case .recording: "Gravando"
    case .paused: "Gravação pausada"
    case .interrupted: "Gravação interrompida"
    }
}

func formattedElapsed(_ elapsed: TimeInterval) -> String {
    let safeElapsed = elapsed.isFinite ? min(max(0, elapsed), 359_999) : 0
    let total = Int(safeElapsed.rounded(.down))
    let hours = total / 3_600
    let minutes = (total % 3_600) / 60
    let seconds = total % 60
    return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, seconds)
        : String(format: "%02d:%02d", minutes, seconds)
}
