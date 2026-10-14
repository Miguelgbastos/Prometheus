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

/// Nomes locais aplicados aos clusters produzidos pela diarização on-device.
struct ParticipantsView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(ProcessingCoordinator.self) private var processing
    let recording: Recording
    let onPlaySample: (TimeInterval, TimeInterval) -> Void

    var body: some View {
        List {
            Section {
                Text("Os falantes são agrupados automaticamente no iPhone. Renomeie cada voz uma vez; o nome será aplicado a todas as falas desse grupo.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section("Detecção") {
                if processing.liveRecordingID == recording.id,
                   processing.transcriptionState == .transcribing {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(processing.transcriptionProgressLabel)
                            .font(.footnote)
                        PrometheusProgressBar(
                            progress: processing.transcriptionProgress,
                            accessibilityLabel: "Progresso da transcrição"
                        )
                    }
                }
                Picker("Quantidade de falantes", selection: expectedSpeakerCount) {
                    Text("Automático").tag(0)
                    ForEach(1...8, id: \.self) { count in
                        Text("\(count)").tag(count)
                    }
                }
                Text("Use Automático normalmente. Informe a quantidade apenas quando você souber quantas pessoas falaram.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button("Detectar falantes agora", systemImage: "waveform.badge.magnifyingglass") {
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
                .disabled(recording.transcripts.isEmpty)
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
    }

    private var expectedSpeakerCount: Binding<Int> {
        Binding(
            get: { recording.expectedSpeakerCount ?? 0 },
            set: { value in
                let previous = recording.expectedSpeakerCount
                let updated = value == 0 ? nil : value
                recording.expectedSpeakerCount = updated
                guard DiarizationConfigurationPolicy.requiresNewDiarization(
                    previousSpeakerCount: previous,
                    newSpeakerCount: updated
                ) else { return }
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
        )
    }

    private func sample(for speaker: Speaker) -> String {
        sampleSegments(for: speaker)
            .map(\.text)
            .joined(separator: " ")
    }

    private func playSample(for speaker: Speaker) {
        let sample = sampleSegments(for: speaker)
        guard let first = sample.first else { return }
        let end = sample.last?.endTime ?? first.endTime
        onPlaySample(first.startTime, min(8, max(1, end - first.startTime)))
    }

    private func sampleSegments(for speaker: Speaker) -> [TranscriptSegment] {
        guard let startIndex = transcriptSegments.firstIndex(where: {
            $0.speakerID == speaker.id
        }) else { return [] }
        let first = transcriptSegments[startIndex]
        var result: [TranscriptSegment] = []
        for segment in transcriptSegments[startIndex...] {
            guard segment.speakerID == speaker.id,
                  segment.startTime < first.startTime + 8 else {
                break
            }
            result.append(segment)
        }
        return result
    }

    private var transcriptSegments: [TranscriptSegment] {
        recording.transcripts
            .max { $0.createdAt < $1.createdAt }?
            .segments
            .sorted { $0.startTime < $1.startTime } ?? []
    }

    private func merge(_ source: Speaker, into target: Speaker) {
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
                Button("Ouvir amostra", systemImage: "play.fill", action: onPlay)
                    .font(.caption)
                Spacer()
                if !mergeTargets.isEmpty {
                    Menu("Mesclar") {
                        ForEach(mergeTargets) { target in
                            Button(target.displayName.isEmpty ? target.localLabel : target.displayName) {
                                onMerge(target)
                            }
                        }
                    }
                    .font(.caption)
                }
            }
        }
    }
}
