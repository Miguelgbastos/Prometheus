import SwiftData
import SwiftUI

nonisolated enum ParticipantAttributionPolicy {
    static let onDeviceDiarizationAvailable = true

    static func shouldShowSpeakerTurns(diarizationAvailable: Bool) -> Bool {
        diarizationAvailable
    }
}

nonisolated enum SpeakerIdentityPolicy {
    static func merging(
        _ current: UUID?,
        source: UUID,
        target: UUID
    ) -> UUID? {
        current == source ? target : current
    }
}

nonisolated enum DiarizationConfigurationPolicy {
    static func requiresNewDiarization(
        previousSpeakerCount: Int?,
        newSpeakerCount: Int?
    ) -> Bool {
        previousSpeakerCount != newSpeakerCount
    }
}

nonisolated enum DiarizationRefreshPolicy {
    static func needsManualCorrectionWarning(
        displayNames: [String],
        hasManualCorrections: Bool
    ) -> Bool {
        hasManualCorrections
            || displayNames.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
}

nonisolated struct SpeakerSample: Equatable, Sendable {
    let startTime: TimeInterval
    let duration: TimeInterval
    let text: String
}

/// A amostra serve para uma pessoa conferir o cluster, por isso escolhemos um
/// bloco contínuo representativo em vez de sempre usar a primeira palavra que
/// o reconhecimento devolveu. Não há identificação biométrica nesta escolha.
nonisolated enum SpeakerSampleSelectionPolicy {
    static let maximumDuration: TimeInterval = 8
    static let maximumCandidateDuration: TimeInterval = 12
    static let maximumGap: TimeInterval = 1.5

    static func preferredSample(
        for speakerID: UUID,
        segments: [TranscriptSegmentDraft]
    ) -> SpeakerSample? {
        let attributed = segments
            .filter { $0.speakerID == speakerID }
            .sorted { $0.startTime < $1.startTime }
        guard !attributed.isEmpty else { return nil }

        var groups: [[TranscriptSegmentDraft]] = []
        for segment in attributed {
            guard let lastGroup = groups.last,
                  let last = lastGroup.last,
                  segment.startTime - last.endTime <= maximumGap,
                  segment.endTime - (lastGroup.first?.startTime ?? segment.startTime)
                    <= maximumCandidateDuration else {
                groups.append([segment])
                continue
            }
            groups[groups.count - 1].append(segment)
        }

        return groups.compactMap { group -> (sample: SpeakerSample, score: Double)? in
            guard let first = group.first,
                  let last = group.last else { return nil }
            let duration = min(maximumDuration, max(0, last.endTime - first.startTime))
            guard duration > 0 else { return nil }
            let sampleEnd = first.startTime + duration
            let text = group
                .filter { $0.startTime < sampleEnd }
                .map(\.text)
                .joined(separator: " ")
            let confidences = group.compactMap(\.confidence)
            let averageConfidence = confidences.isEmpty
                ? 0.5
                : confidences.reduce(0, +) / Double(confidences.count)
            // Dá prioridade à fala sustentada, usando a confiança somente como
            // desempate ponderado — uma pontuação de STT não é confiança de voz.
            let score = duration * (0.5 + (0.5 * averageConfidence))
            return (
                SpeakerSample(
                    startTime: first.startTime,
                    duration: duration,
                    text: text
                ),
                score
            )
        }
        .max { $0.score < $1.score }?
        .sample
    }
}

/// Nomes locais aplicados aos clusters produzidos pela diarização on-device.
struct ParticipantsView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(ProcessingCoordinator.self) private var processing
    @State private var reviewingSpeakerID: UUID?
    @State private var showingRefreshConfirmation = false
    let recording: Recording
    let onPlaySample: (TimeInterval, TimeInterval) -> Void

    var body: some View {
        List {
            Section {
                Text("O iPhone separa as falas por características acústicas da voz nesta reunião. Em caso de dúvida, ele mantém grupos separados em vez de misturar interlocutores. Use a amostra para conferir cada grupo.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            if !recording.transcripts.isEmpty {
                Section("Separação de falantes") {
                    if let legacyExpectedSpeakerCount = recording.expectedSpeakerCount {
                        Text("Esta gravação foi criada com uma referência anterior de \(legacyExpectedSpeakerCount) participantes. Ela será usada como número mínimo na nova identificação.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Recalcule a identificação quando quiser aplicar a versão atual do agrupamento local. O áudio e a transcrição são preservados.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    Button("Reprocessar identificação", systemImage: "arrow.clockwise") {
                        if DiarizationRefreshPolicy.needsManualCorrectionWarning(
                            displayNames: recording.speakers.map(\.displayName),
                            hasManualCorrections: recording.speakers.contains {
                                $0.manuallyAdjusted
                            }
                        ) {
                            showingRefreshConfirmation = true
                        } else {
                            refreshDiarization()
                        }
                    }
                    .disabled(processing.transcriptionState == .transcribing)
                }
            }

            if processing.liveRecordingID == recording.id,
               processing.transcriptionState == .transcribing {
                Section("Identificando falantes") {
                    ProcessingStepStatusView(progress: processing.stepProgress, detail: processing.transcriptionProgressLabel)
                }
            }

            Section("Falantes detectados") {
                if recording.speakers.isEmpty {
                    Text("Os falantes aparecerão aqui após a transcrição e a diarização local.")
                        .foregroundStyle(.secondary)
                }
                ForEach(recording.speakers.sorted(by: { $0.localLabel < $1.localLabel })) { speaker in
                    ParticipantRow(
                        speaker: speaker,
                        sample: sample(for: speaker),
                        onPlay: { playSample(for: speaker) },
                        onReview: { reviewingSpeakerID = speaker.id },
                        mergeTargets: recording.speakers.filter { $0.id != speaker.id },
                        onMerge: { merge(speaker, into: $0) }
                    )
                        .swipeActions {
                            Button("Remover", role: .destructive) { remove(speaker) }
                        }
                }
            }
        }
        .navigationTitle("Falantes")
        .onDisappear { try? modelContext.save() }
        .confirmationDialog(
            "Reprocessar identificação?",
            isPresented: $showingRefreshConfirmation,
            titleVisibility: .visible
        ) {
            Button("Reprocessar", role: .destructive) { refreshDiarization() }
        } message: {
            Text("Os nomes e correções manuais de falas serão substituídos pela nova identificação. O áudio original, a transcrição e as anotações não serão alterados.")
        }
        .sheet(isPresented: Binding(
            get: { reviewingSpeakerID != nil },
            set: { if !$0 { reviewingSpeakerID = nil } }
        )) {
            if let speakerID = reviewingSpeakerID {
                SpeakerTurnReviewView(
                    recording: recording,
                    speakerID: speakerID,
                    onPlaySample: onPlaySample
                )
            }
        }
    }

    private func refreshDiarization() {
        recording.processingJobs.forEach {
            $0.diarizationCheckpointData = nil
        }
        try? modelContext.save()
        Task {
            await processing.rediarize(
                recording: recording,
                in: modelContext
            )
        }
    }

    private func sample(for speaker: Speaker) -> String {
        speakerSample(for: speaker)?.text ?? ""
    }

    private func playSample(for speaker: Speaker) {
        guard let sample = speakerSample(for: speaker) else { return }
        onPlaySample(sample.startTime, sample.duration)
    }

    private func speakerSample(for speaker: Speaker) -> SpeakerSample? {
        SpeakerSampleSelectionPolicy.preferredSample(
            for: speaker.id,
            segments: transcriptSegments.map {
                TranscriptSegmentDraft(
                    startTime: $0.startTime,
                    endTime: $0.endTime,
                    text: $0.text,
                    speakerID: $0.speakerID,
                    confidence: $0.confidence
                )
            }
        )
    }

    private var transcriptSegments: [TranscriptSegment] {
        recording.transcripts
            .max { $0.createdAt < $1.createdAt }?
            .segments
            .sorted { $0.startTime < $1.startTime } ?? []
    }

    private func merge(_ source: Speaker, into target: Speaker) {
        target.manuallyAdjusted = target.manuallyAdjusted || source.manuallyAdjusted
        for transcript in recording.transcripts {
            for segment in transcript.segments {
                segment.speakerID = SpeakerIdentityPolicy.merging(
                    segment.speakerID,
                    source: source.id,
                    target: target.id
                )
            }
        }
        recording.speakers.removeAll { $0.id == source.id }
        modelContext.delete(source)
        try? modelContext.save()
    }

    private func remove(_ speaker: Speaker) {
        for transcript in recording.transcripts {
            for segment in transcript.segments where segment.speakerID == speaker.id {
                segment.speakerID = nil
            }
        }
        recording.speakers.removeAll { $0.id == speaker.id }
        modelContext.delete(speaker)
        try? modelContext.save()
    }
}

private struct ParticipantRow: View {
    @Bindable var speaker: Speaker
    let sample: String
    let onPlay: () -> Void
    let onReview: () -> Void
    let mergeTargets: [Speaker]
    let onMerge: (Speaker) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField(speaker.localLabel, text: $speaker.displayName)
                .textInputAutocapitalization(.words)
                .font(.headline)
                .accessibilityLabel("Nome de \(speaker.localLabel)")
            if !sample.isEmpty {
                Text(sample)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            HStack {
                Button(action: onPlay) {
                    Image(systemName: "play.fill")
                        .font(.title3.weight(.semibold))
                        .frame(minWidth: 26, minHeight: 26)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.circle)
                .controlSize(.extraLarge)
                .accessibilityLabel("Ouvir amostra de \(speaker.displayName.isEmpty ? speaker.localLabel : speaker.displayName)")
                .accessibilityHint("Reproduz até oito segundos desta voz")
                VStack(alignment: .leading, spacing: 3) {
                    Text("Ouvir amostra")
                        .font(.body.weight(.semibold))
                    Text("Trecho de até 8 segundos")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if !mergeTargets.isEmpty {
                    Menu {
                        ForEach(mergeTargets) { target in
                            Button(target.displayName.isEmpty ? target.localLabel : target.displayName) {
                                onMerge(target)
                            }
                        }
                    } label: {
                        Label("Mesclar", systemImage: "arrow.triangle.merge")
                            .font(.body)
                    }
                }
            }
            Button("Revisar falas atribuídas", systemImage: "rectangle.and.pencil.and.ellipsis") {
                onReview()
            }
            .font(.subheadline)
        }
    }
}

private struct SpeakerReviewBlock: Identifiable {
    let id: UUID
    let segmentIDs: [UUID]
    let startTime: TimeInterval
    let endTime: TimeInterval
    let text: String
}

/// Correção local de uma atribuição errada. Ela não altera o áudio original,
/// nem tenta reconhecer a identidade de alguém: somente move trechos que o
/// usuário confirmou como pertencentes a outro interlocutor.
private struct SpeakerTurnReviewView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    let recording: Recording
    let speakerID: UUID
    let onPlaySample: (TimeInterval, TimeInterval) -> Void
    @State private var selectedBlockIDs = Set<UUID>()

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("Selecione apenas os blocos que pertencem a outra pessoa. O Prometheus criará um grupo separado; você poderá nomeá-lo depois.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section("Falas atribuídas a \(speakerLabel)") {
                    if blocks.isEmpty {
                        Text("Não há falas disponíveis para revisar.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(blocks) { block in
                        HStack(alignment: .top, spacing: 12) {
                            Button {
                                toggle(block)
                            } label: {
                                Image(systemName: selectedBlockIDs.contains(block.id)
                                    ? "checkmark.circle.fill"
                                    : "circle")
                                    .font(.title3)
                                    .foregroundStyle(selectedBlockIDs.contains(block.id)
                                        ? Color.accentColor
                                        : Color.secondary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(selectedBlockIDs.contains(block.id)
                                ? "Remover seleção do trecho em \(timeString(block.startTime))"
                                : "Selecionar trecho em \(timeString(block.startTime))")

                            VStack(alignment: .leading, spacing: 5) {
                                Text(block.text)
                                    .lineLimit(3)
                                Text("\(timeString(block.startTime)) – \(timeString(block.endTime))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 4)
                            Button {
                                onPlaySample(
                                    block.startTime,
                                    min(8, max(1, block.endTime - block.startTime))
                                )
                            } label: {
                                Image(systemName: "play.fill")
                                    .frame(width: 36, height: 36)
                                    .foregroundStyle(.white)
                                    .background(Color.accentColor, in: Circle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Ouvir trecho em \(timeString(block.startTime))")
                        }
                    }
                }
            }
            .navigationTitle("Revisar falas")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Concluído") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Separar") { separateSelection() }
                        .disabled(selectedBlockIDs.isEmpty)
                }
            }
        }
    }

    private var speakerLabel: String {
        guard let speaker = recording.speakers.first(where: { $0.id == speakerID }) else {
            return "este falante"
        }
        return speaker.displayName.isEmpty ? speaker.localLabel : speaker.displayName
    }

    private var blocks: [SpeakerReviewBlock] {
        let turns = recording.transcripts
            .max { $0.createdAt < $1.createdAt }?
            .segments
            .filter { $0.speakerID == speakerID }
            .sorted { $0.startTime < $1.startTime } ?? []
        var result: [SpeakerReviewBlock] = []
        for segment in turns {
            guard var last = result.last,
                  segment.startTime - last.endTime <= 1.5,
                  segment.endTime - last.startTime <= 25 else {
                result.append(SpeakerReviewBlock(
                    id: segment.id,
                    segmentIDs: [segment.id],
                    startTime: segment.startTime,
                    endTime: segment.endTime,
                    text: segment.text
                ))
                continue
            }
            last = SpeakerReviewBlock(
                id: last.id,
                segmentIDs: last.segmentIDs + [segment.id],
                startTime: last.startTime,
                endTime: segment.endTime,
                text: "\(last.text) \(segment.text)"
            )
            result[result.count - 1] = last
        }
        return result
    }

    private func toggle(_ block: SpeakerReviewBlock) {
        if selectedBlockIDs.contains(block.id) {
            selectedBlockIDs.remove(block.id)
        } else {
            selectedBlockIDs.insert(block.id)
        }
    }

    private func separateSelection() {
        let selectedSegmentIDs = Set(
            blocks
                .filter { selectedBlockIDs.contains($0.id) }
                .flatMap(\.segmentIDs)
        )
        guard !selectedSegmentIDs.isEmpty else { return }

        let labels = Set(recording.speakers.map(\.localLabel))
        var index = 1
        while labels.contains("Falante \(index)") { index += 1 }
        let newSpeaker = Speaker(
            localLabel: "Falante \(index)",
            manuallyAdjusted: true
        )
        recording.speakers.append(newSpeaker)
        newSpeaker.recording = recording
        modelContext.insert(newSpeaker)

        for transcript in recording.transcripts {
            for segment in transcript.segments where selectedSegmentIDs.contains(segment.id) {
                segment.speakerID = newSpeaker.id
            }
        }
        try? modelContext.save()
        dismiss()
    }
}
