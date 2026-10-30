import SwiftUI

struct MeetingTranscriptView: View {
    let transcript: Transcript
    let speakers: [Speaker]
    let onSeek: (TimeInterval) -> Void

    var body: some View {
        FlowingTranscriptView(
            fallbackText: transcript.text,
            evidence: evidence,
            participantNames: participantNames,
            onSeek: onSeek
        )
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
                speakerName: $0.speakerID.flatMap { names[$0] }, speakerID: $0.speakerID
            )
        }
    }

    private var participantNames: [String] {
        speakers.map {
            $0.displayName.isEmpty ? $0.localLabel : $0.displayName
        }
    }
}

struct FlowingTranscriptView: View {
    let fallbackText: String
    let evidence: [TranscriptEvidence]
    let participantNames: [String]
    let onSeek: (TimeInterval) -> Void

    private var paragraphs: [TranscriptParagraph] {
        TranscriptPresentation.flowingParagraphs(from: evidence)
    }

    var body: some View {
        let renderedParagraphs = paragraphs
        VStack(alignment: .leading, spacing: 18) {
            if !participantNames.isEmpty {
                Text("Participantes: \(participantNames.joined(separator: ", "))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if renderedParagraphs.isEmpty {
                Text(fallbackText)
                    .textSelection(.enabled)
            } else {
                LazyVStack(alignment: .leading, spacing: 18) {
                    ForEach(renderedParagraphs.indices, id: \.self) { index in
                        let paragraph = renderedParagraphs[index]
                        VStack(alignment: .leading, spacing: 5) {
                            if shouldShowSpeakerLabel(
                                at: index,
                                paragraphs: renderedParagraphs
                            ),
                               let speakerName = paragraph.speakerName {
                                Text(speakerName)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }
                            Button {
                                onSeek(paragraph.startTime)
                            } label: {
                                Text(paragraph.text)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .multilineTextAlignment(.leading)
                                    .foregroundStyle(.primary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityHint("Toque duas vezes para ouvir a partir deste parágrafo")
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func shouldShowSpeakerLabel(
        at index: Int,
        paragraphs: [TranscriptParagraph]
    ) -> Bool {
        guard paragraphs[index].speakerName != nil else { return false }
        guard index > 0 else { return true }
        return paragraphs[index - 1].speakerID != paragraphs[index].speakerID
            || paragraphs[index - 1].speakerName != paragraphs[index].speakerName
    }
}
