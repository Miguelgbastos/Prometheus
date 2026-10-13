import SwiftData
import SwiftUI

/// Identificação local, por reunião. Esta tela não faz reconhecimento de voz
/// nem tenta inferir identidades biométricas: o usuário controla cada nome e
/// cada associação de trecho.
struct ParticipantsView: View {
    @Environment(\.modelContext) private var modelContext
    let recording: Recording
    @State private var isAddingParticipant = false
    @State private var participantName = ""

    var body: some View {
        List {
            Section {
                Text("Os nomes ficam apenas nesta reunião. A associação automática de vozes ainda não está habilitada.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section("Participantes") {
                if recording.speakers.isEmpty {
                    Text("Adicione pessoas para identificá-las nos trechos da transcrição.")
                        .foregroundStyle(.secondary)
                }
                ForEach(recording.speakers.sorted(by: { $0.localLabel < $1.localLabel })) { speaker in
                    ParticipantRow(speaker: speaker)
                        .swipeActions {
                            Button("Remover", role: .destructive) { remove(speaker) }
                        }
                }
            }

            Section("Trechos da transcrição") {
                if transcriptSegments.isEmpty {
                    Text("Conclua uma transcrição local para associar participantes aos trechos.")
                        .foregroundStyle(.secondary)
                }
                ForEach(transcriptSegments) { segment in
                    VStack(alignment: .leading, spacing: 7) {
                        Text(segment.text)
                        HStack {
                            Text(timeString(segment.startTime))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Menu(speakerName(for: segment) ?? "Sem participante") {
                                Button("Sem participante") { assign(nil, to: segment) }
                                ForEach(recording.speakers.sorted(by: { $0.localLabel < $1.localLabel })) { speaker in
                                    Button(speaker.displayName.isEmpty ? speaker.localLabel : speaker.displayName) {
                                        assign(speaker.id, to: segment)
                                    }
                                }
                            }
                            .font(.caption)
                        }
                    }
                }
            }
        }
        .navigationTitle("Participantes")
        .toolbar {
            Button("Adicionar", systemImage: "plus") {
                participantName = ""
                isAddingParticipant = true
            }
        }
        .alert("Adicionar participante", isPresented: $isAddingParticipant) {
            TextField("Nome", text: $participantName)
            Button("Cancelar", role: .cancel) {}
            Button("Adicionar") { addParticipant() }
                .disabled(participantName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: {
            Text("O nome ficará disponível somente nesta reunião.")
        }
        .onDisappear { try? modelContext.save() }
    }

    private var transcriptSegments: [TranscriptSegment] {
        recording.transcripts
            .max { $0.createdAt < $1.createdAt }?
            .segments
            .sorted { $0.startTime < $1.startTime } ?? []
    }

    private func speakerName(for segment: TranscriptSegment) -> String? {
        guard let id = segment.speakerID,
              let speaker = recording.speakers.first(where: { $0.id == id }) else { return nil }
        return speaker.displayName.isEmpty ? speaker.localLabel : speaker.displayName
    }

    private func addParticipant() {
        let name = participantName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let speaker = Speaker(
            displayName: name,
            localLabel: "Participante \(recording.speakers.count + 1)"
        )
        speaker.recording = recording
        recording.speakers.append(speaker)
        modelContext.insert(speaker)
        try? modelContext.save()
    }

    private func assign(_ speakerID: UUID?, to segment: TranscriptSegment) {
        segment.speakerID = speakerID
        try? modelContext.save()
    }

    private func remove(_ speaker: Speaker) {
        for transcript in recording.transcripts {
            for segment in transcript.segments where segment.speakerID == speaker.id {
                segment.speakerID = nil
            }
        }
        modelContext.delete(speaker)
        try? modelContext.save()
    }
}

private struct ParticipantRow: View {
    @Bindable var speaker: Speaker

    var body: some View {
        TextField(speaker.localLabel, text: $speaker.displayName)
            .textInputAutocapitalization(.words)
            .accessibilityLabel("Nome de \(speaker.localLabel)")
    }
}
