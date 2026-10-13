import SwiftUI

struct MeetingTranscriptView: View {
    let transcript: Transcript
    let recordingDuration: TimeInterval
    let speakers: [Speaker]
    let onSeek: (TimeInterval) -> Void

    @State private var windowStart: TimeInterval = 0

    var body: some View {
        if evidence.isEmpty {
            Text(transcript.text)
        } else {
            VStack(alignment: .leading, spacing: 14) {
                Text(transcript.languageIdentifier)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                navigator

                if visibleParagraphs.isEmpty {
                    ContentUnavailableView(
                        "Nenhum trecho neste intervalo",
                        systemImage: "text.line.first.and.arrowtriangle.forward"
                    )
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                } else {
                    ForEach(visibleParagraphs) { paragraph in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 8) {
                                Button(timeString(paragraph.startTime)) { onSeek(paragraph.startTime) }
                                    .font(.caption)
                                if let speakerName = paragraph.speakerName {
                                    Text(speakerName)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Text(paragraph.text)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 4)
                    }
                }

                HStack {
                    Button("‹ Trecho anterior") { moveWindow(by: -1) }
                        .disabled(windowIndex == 0)
                    Spacer()
                    Button("Próximo trecho ›") { moveWindow(by: 1) }
                        .disabled(windowIndex >= windowCount - 1)
                }
                .font(.subheadline)

                Text("Toque em um horário para ouvir exatamente aquele ponto do áudio.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .onAppear { windowStart = normalizedWindowStart(windowStart) }
            .onChange(of: recordingDuration) { _, _ in
                windowStart = normalizedWindowStart(windowStart)
            }
        }
    }

    private var evidence: [TranscriptEvidence] {
        let names = Dictionary(uniqueKeysWithValues: speakers.map {
            ($0.id, $0.displayName.isEmpty ? $0.localLabel : $0.displayName)
        })
        return transcript.segments.map {
            TranscriptEvidence(
                id: $0.id,
                startTime: $0.startTime,
                endTime: $0.endTime,
                text: $0.text,
                speakerName: $0.speakerID.flatMap { names[$0] }
            )
        }
    }

    private var totalDuration: TimeInterval {
        TranscriptPresentation.totalDuration(for: evidence, recordingDuration: recordingDuration)
    }

    private var windowCount: Int {
        TranscriptPresentation.windowCount(totalDuration: totalDuration)
    }

    private var windowIndex: Int {
        min(windowCount - 1, max(0, Int((windowStart / TranscriptPresentation.defaultWindowDuration).rounded())))
    }

    private var visibleParagraphs: [TranscriptParagraph] {
        TranscriptPresentation.paragraphs(from: evidence, start: windowStart)
    }

    private var windowEnd: TimeInterval {
        min(totalDuration, windowStart + TranscriptPresentation.defaultWindowDuration)
    }

    /// `Slider` exige um intervalo estritamente crescente. Em reuniões curtas
    /// não há uma segunda janela, portanto não criamos um controle 0...0.
    private var maximumNavigableStart: TimeInterval {
        max(0, totalDuration - TranscriptPresentation.defaultWindowDuration)
    }

    private var navigator: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Trecho \(windowIndex + 1) de \(windowCount)")
                    .font(.subheadline.weight(.medium))
                Spacer()
                Text("\(timeString(windowStart)) — \(timeString(windowEnd))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if maximumNavigableStart > 0 {
                Slider(
                    value: Binding(
                        get: { windowStart },
                        set: { windowStart = normalizedWindowStart($0) }
                    ),
                    in: 0...maximumNavigableStart,
                    step: TranscriptPresentation.defaultWindowDuration
                )
            } else {
                Text("Esta reunião cabe em um único trecho.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Text("00:00")
                Spacer()
                Text(timeString(totalDuration))
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
        .padding(14)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Navegação por trechos da transcrição")
        .accessibilityValue("Trecho \(windowIndex + 1) de \(windowCount), de \(timeString(windowStart)) até \(timeString(windowEnd))")
    }

    private func moveWindow(by offset: Int) {
        let target = TimeInterval(windowIndex + offset) * TranscriptPresentation.defaultWindowDuration
        windowStart = normalizedWindowStart(target)
    }

    private func normalizedWindowStart(_ value: TimeInterval) -> TimeInterval {
        TranscriptPresentation.normalizedWindowStart(value, totalDuration: totalDuration)
    }
}
