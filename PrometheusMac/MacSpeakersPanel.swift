import SwiftUI

/// Reutiliza os cartões e controles nativos já usados para falantes do iPhone.
struct MacSpeakersPanel: View {
    let envelope: CloudRecordingEnvelope
    let audioURL: URL?
    let transcription: MacTranscriptionCoordinator
    let diarization: MacDiarizationCoordinator
    let playback: MacAudioPlaybackController
    @State private var names: [UUID: String] = [:]
    @State private var confirmingReanalysis = false
    private struct Merge {
        let source: UUID
        let target: UUID
        let checkpoint: MacTranscriptionCheckpoint
    }
    @State private var pendingMerge: Merge?

    private var checkpoint: MacTranscriptionCheckpoint? {
        guard let value = transcription.checkpoints[envelope.id], value.matches(envelope) else { return nil }
        return value
    }

    var body: some View {
        MeetingPanel("Vozes identificadas no Mac", symbol: "person.2.wave.2") {
            if diarization.activeRecordingID == envelope.id {
                if diarization.progress == 0 {
                    ProgressView("Preparando modelos e primeira janela…")
                } else {
                    ProgressView(value: diarization.progress)
                        .accessibilityLabel("Janelas de identificação concluídas no Mac")
                }
                Text(diarization.message).foregroundStyle(.secondary)
                Button("Pausar identificação") { diarization.cancel() }.buttonStyle(.bordered)
            } else if let checkpoint, checkpoint.diarizationComplete == true {
                Text("Grupos acústicos estimados. Ouça os trechos e dê um nome a cada voz. Trechos que cruzam grupos podem ficar sem atribuição para evitar uma associação indevida.")
                    .foregroundStyle(.secondary)
                if checkpoint.speakerReviewData != nil, (try? MacSpeakerReview.load(from: checkpoint)) == nil {
                    Text("A revisão local não corresponde a esta identificação. Os grupos automáticos estão sendo exibidos; nenhuma correção foi apagada.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                ForEach(MacDiarizationPresentation.speakerIDs(in: checkpoint), id: \.self) { speaker in
                    HStack(spacing: 16) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(MacDiarizationPresentation.name(for: speaker, in: checkpoint)).font(.headline)
                            TextField("Nome desta voz", text: Binding(get: {
                                names[speaker] ?? checkpoint.speakerNames?[speaker] ?? ""
                            }, set: { names[speaker] = String($0.prefix(80)) }))
                                .textFieldStyle(.roundedBorder).controlSize(.large)
                        }
                        if let audioURL, let sample = sample(for: speaker, in: checkpoint) {
                            Button("Ouvir voz", systemImage: "play.fill") {
                                playback.play(from: sample.startTime, url: audioURL)
                            }.buttonStyle(.bordered).controlSize(.large)
                        }
                        Button("Salvar nome") {
                            let proposed = names[speaker] ?? ""
                            Task {
                                await diarization.rename(speaker, name: proposed, envelope: envelope, transcription: transcription)
                                if names[speaker] == proposed && diarization.errors[envelope.id] == nil { names[speaker] = nil }
                            }
                        }
                        .buttonStyle(.bordered).disabled(names[speaker] == nil || transcription.isBusy)
                        if MacDiarizationPresentation.speakerIDs(in: checkpoint).count > 1 {
                            Menu("Mesclar com…") {
                                ForEach(MacDiarizationPresentation.speakerIDs(in: checkpoint).filter { $0 != speaker }, id: \.self) { target in
                                    Button(MacDiarizationPresentation.name(for: target, in: checkpoint)) {
                                        pendingMerge = Merge(source: speaker, target: target, checkpoint: checkpoint)
                                    }
                                }
                            }
                            .disabled(transcription.isBusy)
                            .accessibilityLabel("Mesclar \(MacDiarizationPresentation.name(for: speaker, in: checkpoint)) com outra voz")
                        }
                    }
                    .padding(.vertical, 8)
                    Divider()
                }
                if !(checkpoint.speakerReviewUndo ?? []).isEmpty {
                    Button("Desfazer correção de voz", systemImage: "arrow.uturn.backward") {
                        Task { await diarization.review(checkpoint, envelope: envelope, transcription: transcription, undo: true) }
                    }
                    .buttonStyle(.bordered).disabled(transcription.isBusy)
                }
                Button("Refazer identificação de vozes", systemImage: "arrow.clockwise") {
                    confirmingReanalysis = true
                }
                .buttonStyle(.glass).controlSize(.large)
                .disabled(audioURL == nil || transcription.isBusy)
                .accessibilityIdentifier("mac.speakers.reidentify")
            } else {
                Text("Separe as vozes usando a cópia local do áudio. Na primeira execução, o Mac baixa os modelos necessários; nenhum áudio é enviado para reconhecimento externo.")
                    .foregroundStyle(.secondary)
                Button(checkpoint?.diarizationData == nil ? "Identificar vozes no Mac" : "Retomar identificação no Mac") {
                    guard let audioURL else { return }
                    diarization.start(envelope, url: audioURL, transcription: transcription)
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                .disabled(audioURL == nil || checkpoint?.isComplete != true || transcription.isBusy)
                if checkpoint?.isComplete != true {
                    Text("Conclua a transcrição do Mac na aba Transcrição antes de identificar as vozes.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if let error = diarization.errors[envelope.id] { Text(error).font(.callout).foregroundStyle(.secondary) }
            Text("Os grupos, perfis e nomes do Mac ficam somente neste Mac nesta etapa. Os falantes do iPhone não são alterados.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .alert("Refazer a identificação de vozes?", isPresented: $confirmingReanalysis) {
            Button("Refazer identificação") {
                guard let audioURL else { return }
                diarization.start(envelope, url: audioURL, transcription: transcription, reprocess: true)
            }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("O Mac analisará o áudio novamente sem pedir a quantidade de pessoas. A identificação atual, seus nomes e correções serão substituídos. O áudio original será mantido.")
        }
        .confirmationDialog("Mesclar estes grupos de voz?", isPresented: Binding(
            get: { pendingMerge != nil }, set: { if !$0 { pendingMerge = nil } }
        ), presenting: pendingMerge) { merge in
            Button("Mesclar vozes") {
                Task {
                    await diarization.review(merge.checkpoint, envelope: envelope, transcription: transcription,
                        source: merge.source, target: merge.target)
                }
            }
            Button("Cancelar", role: .cancel) {}
        } message: { merge in
            Text("As falas de \(MacDiarizationPresentation.name(for: merge.source, in: merge.checkpoint)) serão agrupadas em \(MacDiarizationPresentation.name(for: merge.target, in: merge.checkpoint)). O nome do destino será mantido. Você pode desfazer; o áudio e os grupos do iPhone não serão alterados.")
        }
    }

    private func sample(for speaker: UUID, in checkpoint: MacTranscriptionCheckpoint) -> DiarizationSegmentDraft? {
        let review = try? MacSpeakerReview.load(from: checkpoint)
        if !(review?.assignments ?? []).isEmpty {
            // Após uma revisão, não toca uma amostra do antigo grupo acústico.
            guard let transcript = diarization.displayTranscript(for: checkpoint) else { return nil }
            guard let sample = transcript.segments.filter({ $0.speakerID == speaker && $0.endTime > $0.startTime })
                .max(by: { $0.endTime - $0.startTime < $1.endTime - $1.startTime }) else { return nil }
            return .init(speakerID: speaker, startTime: sample.startTime, endTime: sample.endTime, confidence: sample.confidence)
        }
        let turns = (MacDiarizationPresentation.state(in: checkpoint)?.windows.flatMap(\.segments) ?? []).map { turn in
            DiarizationSegmentDraft(speakerID: review?.speaker(for: turn.speakerID) ?? turn.speakerID,
                startTime: turn.startTime, endTime: turn.endTime, confidence: turn.confidence)
        }
        return turns.filter { turn in
            turn.speakerID == speaker && turn.endTime - turn.startTime >= 0.5
                && !turns.contains {
                    $0.speakerID != speaker && min(turn.endTime, $0.endTime) > max(turn.startTime, $0.startTime)
                }
        }.max { $0.endTime - $0.startTime < $1.endTime - $1.startTime }
    }
}
