import Foundation

/// Modelo de leitura. Agrupa fragmentos consecutivos da mesma voz sem mudar
/// a transcrição sincronizada nem atravessar a identidade de um falante.
nonisolated enum MacTranscriptPresentation {
    struct Paragraph: Identifiable, Sendable, Equatable {
        let segment: CloudTranscriptSegment
        let sourceSegmentIDs: [UUID]
        var id: UUID { segment.id }
    }
    static let windowDuration: TimeInterval = 300

    static func pageCount(for transcript: CloudTranscript) -> Int {
        let end = transcript.segments.map(\.endTime).filter { $0.isFinite && $0 >= 0 }.max() ?? 0
        return max(1, Int(ceil(min(end, 604_800) / windowDuration)))
    }

    static func paragraphs(in transcript: CloudTranscript, page: Int) -> [CloudTranscriptSegment] {
        reviewableParagraphs(in: transcript, page: page).map(\.segment)
    }

    static func reviewableParagraphs(in transcript: CloudTranscript, page: Int) -> [Paragraph] {
        let index = min(max(0, page), pageCount(for: transcript) - 1)
        let start = Double(index) * windowDuration
        let end = start + windowDuration
        let segments = transcript.segments.filter {
            $0.startTime.isFinite && $0.endTime.isFinite && $0.startTime >= start && $0.startTime < end
                && $0.endTime >= $0.startTime && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        .sorted { $0.startTime < $1.startTime }
        var paragraphs: [Paragraph] = []
        for segment in segments {
            if let previousParagraph = paragraphs.last,
               case let previous = previousParagraph.segment,
               previous.speakerID == segment.speakerID,
               segment.startTime - previous.endTime <= 2,
               segment.endTime - previous.startTime <= 40,
               previous.text.count + segment.text.count < 500 {
                let separator = segment.text.first.map { ",.;:!?…".contains($0) } == true ? "" : " "
                let combined = CloudTranscriptSegment(
                    id: previous.id, startTime: previous.startTime,
                    endTime: max(previous.endTime, segment.endTime),
                    text: previous.text.trimmingCharacters(in: .whitespacesAndNewlines)
                        + separator + segment.text.trimmingCharacters(in: .whitespacesAndNewlines),
                    speakerID: previous.speakerID, confidence: nil)
                paragraphs[paragraphs.count - 1] = Paragraph(segment: combined,
                    sourceSegmentIDs: previousParagraph.sourceSegmentIDs + [segment.id])
            } else {
                paragraphs.append(Paragraph(segment: segment, sourceSegmentIDs: [segment.id]))
            }
        }
        return paragraphs
    }
}
