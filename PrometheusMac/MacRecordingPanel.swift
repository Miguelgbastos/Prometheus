import SwiftUI

struct MacRecordingPanel: View {
    @Bindable var recording: MacRecordingController
    var ready: Bool = true
    var close: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                Label(recording.state == .paused ? "Gravação pausada" : "Gravar no Mac", systemImage: "mic.fill")
                    .font(.title2.bold())
                Spacer()
                if !recording.hasSession {
                    Button("Voltar à biblioteca", systemImage: "xmark", action: close)
                        .labelStyle(.iconOnly).buttonStyle(.bordered).help("Voltar à biblioteca")
                }
                Text(formattedDuration(recording.elapsed)).font(.largeTitle.monospacedDigit())
                    .accessibilityLabel("Duração da gravação")
            }
            if !recording.hasSession {
                Toggle("Incluir áudio do Mac", isOn: Binding(
                    get: { recording.captureMode == .online },
                    set: { recording.captureMode = $0 ? .online : .microphone }))
                    .toggleStyle(.switch)
                TextField("Nome da reunião (opcional)", text: $recording.title)
                    .textFieldStyle(.roundedBorder).controlSize(.large)
                if recording.captureMode == .online {
                    Text("Capta seu microfone e os sons reproduzidos no Mac, incluindo Meet, Zoom ou Teams, mesmo com fones. Outros aplicativos e notificações também podem entrar na gravação. Use fones para evitar eco.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Text(recording.captureMode == .microphone
                     ? "Usa a entrada selecionada nos Ajustes de Som. O áudio é salvo neste Mac e sincroniza conforme seus ajustes do iCloud."
                     : "Ao parar, o áudio é salvo e processado conforme suas preferências. A sincronização segue seus ajustes do iCloud.")
                    .foregroundStyle(.secondary)
            } else if recording.sessionMode == .online {
                Label("Microfone e áudio do Mac", systemImage: "headphones")
            }
            ProgressView(value: recording.level).tint(.red)
                .accessibilityLabel(recording.hasSession && recording.sessionMode == .online ? "Nível do áudio captado" : "Nível do microfone")
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) { controls }
                VStack(alignment: .leading, spacing: 16) { controls }
            }
            if let error = recording.errorMessage {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            } else if recording.lastSavedID != nil && !recording.hasSession {
                Label("Gravação salva na biblioteca deste Mac", systemImage: "checkmark.circle")
                    .foregroundStyle(.secondary)
            }
        }
        .padding(24)
        .frame(maxWidth: 720)
        .background(.regularMaterial, in: .rect(cornerRadius: 24))
        .padding(24)
    }

    @ViewBuilder private var controls: some View {
        switch recording.state {
        case .idle:
            RecordingStartButton { Task { await recording.start() } }
                .disabled(!ready)
                .help("Iniciar gravação")
                .accessibilityIdentifier("mac.startRecording")
        case .requestingPermission:
            ProgressView("Preparando captura…")
        case .recording, .paused:
            Button(recording.state == .paused ? "Retomar" : "Pausar",
                   systemImage: recording.state == .paused ? "play.fill" : "pause.fill") {
                if recording.state == .paused { recording.resume() } else { recording.pause() }
            }
            .buttonStyle(.glass).controlSize(.extraLarge).accessibilityIdentifier("mac.pauseResumeRecording")
            Button("Parar e salvar", systemImage: "stop.fill") { Task { await recording.stop() } }
                .buttonStyle(.glassProminent).tint(.red).controlSize(.extraLarge)
                .accessibilityIdentifier("mac.stopRecording")
        case .saving:
            ProgressView("Salvando áudio…")
        case .awaitingSave:
            Button("Tentar salvar novamente", systemImage: "arrow.clockwise") { Task { await recording.stop() } }
                .buttonStyle(.borderedProminent).controlSize(.large)
        }
    }
}
