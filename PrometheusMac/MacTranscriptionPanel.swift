import SwiftUI

struct MacTranscriptionPanel: View {
    let envelope: CloudRecordingEnvelope
    let audioURL: URL?
    @Bindable var coordinator: MacTranscriptionCoordinator
    let playback: MacAudioPlaybackController
    let library: CloudLibraryViewModel
    let diarization: MacDiarizationCoordinator
    var showsTranscript = true
    @State private var page = 0
    @State private var exportStatus: String?
    @State private var resourceStatus = "Verificando recursos do idioma…"
    @State private var pendingSpeakerPublication: MacTranscriptionCheckpoint?
    @State private var sendingSpeakers = false
    @State private var speakerPublicationError: String?
    @AppStorage("macRefinementProfile") private var refinementProfile: MacRefinementProfile = .quality

    private var checkpoint: MacTranscriptionCheckpoint? {
        guard let value = coordinator.checkpoints[envelope.recordingID], value.matches(envelope) else { return nil }
        return value
    }
    private var isActive: Bool { coordinator.activeRecordingID == envelope.recordingID }

    var body: some View {
        MeetingPanel(checkpoint?.isComplete == true && showsTranscript ? "Transcrição" : "Processamento no Mac", symbol: "desktopcomputer") {
            if isActive {
                ProgressView(value: coordinator.progress)
                    .accessibilityLabel("Trechos concluídos no Mac")
                HStack {
                    Text(coordinator.message).foregroundStyle(.secondary)
                    Spacer()
                    Button("Pausar processamento") { coordinator.cancel() }.buttonStyle(.bordered)
                }
            } else if let checkpoint, checkpoint.isComplete {
                Label("Transcrição salva neste Mac", systemImage: "checkmark.circle")
                    .foregroundStyle(.secondary)
                if showsTranscript {
                    localTranscript(diarization.displayTranscript(for: checkpoint) ?? checkpoint.transcript, checkpoint: checkpoint)
                }
                DisclosureGroup("Ações da transcrição") {
                if !(checkpoint.speakerReviewUndo ?? []).isEmpty {
                    Button("Desfazer correção de voz", systemImage: "arrow.uturn.backward") {
                        Task { await diarization.edit(.undo, expected: checkpoint, envelope: envelope, transcription: coordinator) }
                    }.buttonStyle(.bordered).disabled(coordinator.isBusy)
                }
                Button("Exportar transcrição do Mac") {
                    do {
                        if let url = try MacMeetingExport.saveLocalTranscript(checkpoint.transcript, title: envelope.title) {
                            exportStatus = "Cópia salva em \(url.lastPathComponent)."
                        }
                    } catch { exportStatus = "Não foi possível salvar a cópia: \(error.localizedDescription)" }
                }
                .buttonStyle(.bordered)
                if coordinator.analyzingRecordingID == envelope.recordingID {
                    HStack {
                        ProgressView("Gerando resumo e tarefas desta versão…")
                        Button("Cancelar resumo") { coordinator.cancel() }.buttonStyle(.bordered)
                    }
                } else if checkpoint.analysis != nil {
                    Label("Resumo e tarefas salvos · consulte a aba Resultados", systemImage: "checkmark.circle")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    Button("Gerar resumo e tarefas desta versão") { coordinator.analyze(envelope, profile: refinementProfile) }
                        .buttonStyle(.bordered)
                        .disabled(coordinator.isBusy)
                }
                if envelope.state == "restored" {
                    Text("O áudio e o histórico desta restauração seguem a sincronização automática do iCloud. Novas versões geradas depois da restauração ainda não atualizam esse histórico; você pode preservá-las exportando um ZIP nos Ajustes.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                Button(library.syncEnabled ? "Enviar versão ao iPhone" : "Guardar versão para enviar depois") {
                    Task { await library.sendTranscription(checkpoint) }
                }
                .buttonStyle(.bordered)
                Text("O envio inclui o resumo já concluído e cria uma versão separada em Resultados no iPhone. O texto original e os falantes não são substituídos.")
                    .font(.caption).foregroundStyle(.secondary)
                if checkpoint.diarizationComplete == true {
                    Button(sendingSpeakers ? "Preparando envio com vozes…" : "Enviar com vozes do Mac") {
                        pendingSpeakerPublication = checkpoint
                    }
                    .buttonStyle(.bordered).disabled(coordinator.isBusy || sendingSpeakers)
                    Text("Inclui os nomes e as atribuições desta versão, sem perfis acústicos. Requer a versão atualizada do Prometheus no iPhone.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                }
                }
            } else {
                Text("Crie uma versão da transcrição com o áudio e os recursos locais da Apple neste Mac.")
                    .foregroundStyle(.secondary)
                Text(resourceStatus).font(.caption).foregroundStyle(.secondary)
                if let checkpoint, !checkpoint.chunks.isEmpty {
                    Text("\(checkpoint.chunks.count) de \(checkpoint.totalChunks) trechos já salvos")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Button(checkpoint == nil ? "Transcrever áudio no Mac" : "Retomar transcrição no Mac") {
                    guard let audioURL else { return }
                    coordinator.start(envelope, url: audioURL)
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                .disabled(audioURL == nil || coordinator.isBusy)
                if audioURL == nil {
                    Text("Baixe o áudio pelo player abaixo para começar.").font(.caption).foregroundStyle(.secondary)
                }
                if let active = coordinator.activeRecordingID, active != envelope.recordingID {
                    Text("Outra reunião está sendo transcrita no Mac. Você pode continuar consultando esta reunião.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if let error = coordinator.errors[envelope.recordingID] {
                Text(error).font(.callout).foregroundStyle(.secondary)
            }
            if let error = diarization.errors[envelope.id] {
                Text(error).font(.callout).foregroundStyle(.secondary)
            }
            if let speakerPublicationError { Text(speakerPublicationError).font(.callout).foregroundStyle(.secondary) }
            if let exportStatus { Text(exportStatus).font(.caption).foregroundStyle(.secondary) }
            if let checkpoint, let status = library.deliveryMessage(for: checkpoint) {
                Text(status).font(.caption).foregroundStyle(.secondary)
            }
        }
        .confirmationDialog("Enviar as vozes do Mac ao iPhone?", isPresented: Binding(
            get: { pendingSpeakerPublication != nil }, set: { if !$0 { pendingSpeakerPublication = nil } }
        ), presenting: pendingSpeakerPublication) { snapshot in
            Button("Enviar versão com vozes") { sendSpeakers(snapshot) }
            Button("Cancelar", role: .cancel) {}
        } message: { _ in
            Text("Será enviada uma cópia com nomes, atribuições e o resumo disponível. Ela aparecerá separadamente em Resultados no iPhone, sem substituir o texto nem os falantes originais.")
        }
        .task(id: envelope.audio) {
            resourceStatus = await MacAppleSpeechRecognizer.resourceStatus(
                locale: envelope.languageIdentifier ?? envelope.transcript?.languageIdentifier ?? "pt-BR")
        }
    }

    private func sendSpeakers(_ snapshot: MacTranscriptionCheckpoint) {
        guard !sendingSpeakers, !coordinator.isBusy else { return }
        sendingSpeakers = true
        speakerPublicationError = nil
        Task {
            defer { sendingSpeakers = false }
            do {
                let version = try await Task.detached(priority: .userInitiated) {
                    try MacSpeakerPublication.make(from: snapshot)
                }.value
                guard let current = checkpoint, current.transcriptID == snapshot.transcriptID,
                      current.diarizationData == snapshot.diarizationData,
                      current.speakerReviewData == snapshot.speakerReviewData,
                      current.speakerNames == snapshot.speakerNames, current.analysis == snapshot.analysis else {
                    speakerPublicationError = "A versão mudou durante a preparação. Confira as vozes e confirme o envio novamente."
                    return
                }
                await library.sendTranscription(snapshot, version: version)
            } catch {
                speakerPublicationError = "Não foi possível preparar o envio com vozes. As correções e o áudio foram preservados no Mac."
            }
        }
    }

    @ViewBuilder private func localTranscript(_ transcript: CloudTranscript, checkpoint: MacTranscriptionCheckpoint) -> some View {
        let pages = MacTranscriptPresentation.pageCount(for: transcript)
        if pages > 1 {
            Picker("Trecho da transcrição do Mac", selection: $page) {
                ForEach(0 ..< pages, id: \.self) { index in
                    Text("Trecho \(index + 1) · \(formattedDuration(Double(index) * 300))").tag(index)
                }
            }
            .frame(maxWidth: 300)
        }
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(MacTranscriptPresentation.reviewableParagraphs(in: transcript, page: page)) { paragraph in
                HStack(alignment: .top) {
                    TranscriptSegmentRow(segment: paragraph.segment,
                        speakerName: paragraph.segment.speakerID.map { MacDiarizationPresentation.name(for: $0, in: checkpoint) }
                            ?? (checkpoint.diarizationComplete == true ? "Sem identificação" : nil),
                        playback: playback, audioURL: audioURL)
                    if checkpoint.diarizationComplete == true {
                        Menu { voiceActions(paragraph, checkpoint: checkpoint) } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                        .menuStyle(.borderlessButton).fixedSize().padding(.top, 18)
                        .help("Corrigir a voz deste trecho")
                        .accessibilityLabel("Corrigir voz do trecho em \(formattedDuration(paragraph.segment.startTime))")
                        .disabled(coordinator.isBusy)
                    }
                }
                .contextMenu {
                    if checkpoint.diarizationComplete == true { voiceActions(paragraph, checkpoint: checkpoint) }
                }
                Divider()
            }
        }
    }

    @ViewBuilder private func voiceActions(_ paragraph: MacTranscriptPresentation.Paragraph,
                                          checkpoint: MacTranscriptionCheckpoint) -> some View {
        Group {
            Menu("Atribuir fala a") {
                ForEach(MacDiarizationPresentation.speakerIDs(in: checkpoint), id: \.self) { speaker in
                    Button(MacDiarizationPresentation.name(for: speaker, in: checkpoint)) {
                        change(.assign(paragraph.sourceSegmentIDs, speaker), checkpoint: checkpoint)
                    }
                }
            }
            Button("Separar como nova voz") { change(.separate(paragraph.sourceSegmentIDs), checkpoint: checkpoint) }
            Button("Deixar sem identificação") { change(.assign(paragraph.sourceSegmentIDs, nil), checkpoint: checkpoint) }
            Divider()
            Button("Restaurar identificação automática") { change(.automatic(paragraph.sourceSegmentIDs), checkpoint: checkpoint) }
        }
        .disabled(coordinator.isBusy)
    }

    private func change(_ edit: MacSpeakerEdit, checkpoint: MacTranscriptionCheckpoint) {
        Task { await diarization.edit(edit, expected: checkpoint, envelope: envelope, transcription: coordinator) }
    }
}
