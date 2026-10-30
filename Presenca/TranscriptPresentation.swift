import Foundation

/// Evidência de fala independente de SwiftData. A projeção permite organizar
/// a leitura em background/testes sem expor modelos persistidos ao algoritmo.
nonisolated struct TranscriptEvidence: Identifiable, Sendable, Equatable {
    let id: UUID
    let startTime: TimeInterval
    let endTime: TimeInterval
    let text: String
    let speakerName: String?
    let speakerID: UUID?

    init(
        id: UUID = UUID(),
        startTime: TimeInterval,
        endTime: TimeInterval,
        text: String,
        speakerName: String? = nil,
        speakerID: UUID? = nil
    ) {
        self.id = id
        self.startTime = startTime
        self.endTime = endTime
        self.text = text
        self.speakerName = speakerName
        self.speakerID = speakerID
    }
}

nonisolated struct TranscriptParagraph: Identifiable, Sendable, Equatable {
    let id: UUID
    let startTime: TimeInterval
    let endTime: TimeInterval
    let text: String
    let speakerName: String?
    var speakerID: UUID? = nil
}

/// Mantém a transcrição navegável para reuniões longas. Um trecho tem tamanho
/// previsível e os segmentos de reconhecimento são agrupados em parágrafos,
/// não renderizados como uma lista de palavras ou segundos.
nonisolated enum TranscriptPresentation {
    static let defaultWindowDuration: TimeInterval = 5 * 60
    static let maximumParagraphLength = 520
    static let paragraphGap: TimeInterval = 3

    static func totalDuration(for evidence: [TranscriptEvidence], recordingDuration: TimeInterval) -> TimeInterval {
        max(recordingDuration, evidence.map(\.endTime).max() ?? 0)
    }

    static func windowCount(totalDuration: TimeInterval, windowDuration: TimeInterval = defaultWindowDuration) -> Int {
        max(1, Int(ceil(max(0, totalDuration) / windowDuration)))
    }

    static func normalizedWindowStart(
        _ value: TimeInterval,
        totalDuration: TimeInterval,
        windowDuration: TimeInterval = defaultWindowDuration
    ) -> TimeInterval {
        let maximum = max(0, totalDuration - windowDuration)
        let snapped = (value / windowDuration).rounded() * windowDuration
        return min(max(0, snapped), maximum)
    }

    static func paragraphs(
        from evidence: [TranscriptEvidence],
        start: TimeInterval,
        windowDuration: TimeInterval = defaultWindowDuration
    ) -> [TranscriptParagraph] {
        let end = start + windowDuration
        let visible = evidence
            .filter { $0.endTime >= start && $0.startTime < end }
            .sorted { $0.startTime < $1.startTime }

        var result: [TranscriptParagraph] = []
        var current: TranscriptParagraph?

        for item in visible {
            let cleaned = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else { continue }

            guard let paragraph = current else {
                current = TranscriptParagraph(
                    id: item.id,
                    startTime: item.startTime,
                    endTime: item.endTime,
                    text: cleaned,
                    speakerName: item.speakerName, speakerID: item.speakerID
                )
                continue
            }

            let changesSpeaker = paragraph.speakerID != item.speakerID || paragraph.speakerName != item.speakerName
            let hasLongGap = item.startTime - paragraph.endTime >= paragraphGap
            let wouldBeTooLong = paragraph.text.count + cleaned.count + 1 > maximumParagraphLength

            if changesSpeaker || hasLongGap || wouldBeTooLong {
                result.append(paragraph)
                current = TranscriptParagraph(
                    id: item.id,
                    startTime: item.startTime,
                    endTime: item.endTime,
                    text: cleaned,
                    speakerName: item.speakerName, speakerID: item.speakerID
                )
            } else {
                current = TranscriptParagraph(
                    id: paragraph.id,
                    startTime: paragraph.startTime,
                    endTime: item.endTime,
                    text: append(cleaned, to: paragraph.text),
                    speakerName: paragraph.speakerName, speakerID: paragraph.speakerID
                )
            }
        }

        if let current { result.append(current) }
        return result
    }

    /// Documento contínuo: chunks e janelas de processamento não participam
    /// da apresentação. Pausas longas e tamanho de leitura criam parágrafos
    /// naturais, preservando o primeiro timestamp apenas para seek opcional.
    static func flowingParagraphs(
        from evidence: [TranscriptEvidence]
    ) -> [TranscriptParagraph] {
        let ordered = evidence.sorted { $0.startTime < $1.startTime }
        var result: [TranscriptParagraph] = []
        var current: TranscriptParagraph?

        for item in ordered {
            let cleaned = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else { continue }
            guard let paragraph = current else {
                current = TranscriptParagraph(
                    id: item.id,
                    startTime: item.startTime,
                    endTime: item.endTime,
                    text: cleaned,
                    speakerName: item.speakerName, speakerID: item.speakerID
                )
                continue
            }

            let hasLongGap = item.startTime - paragraph.endTime >= paragraphGap
            let changesSpeaker = item.speakerID != paragraph.speakerID || item.speakerName != paragraph.speakerName
            let wouldBeTooLong = paragraph.text.count + cleaned.count + 1 > maximumParagraphLength
            if changesSpeaker || hasLongGap || wouldBeTooLong {
                result.append(paragraph)
                current = TranscriptParagraph(
                    id: item.id,
                    startTime: item.startTime,
                    endTime: item.endTime,
                    text: cleaned,
                    speakerName: item.speakerName, speakerID: item.speakerID
                )
            } else {
                current = TranscriptParagraph(
                    id: paragraph.id,
                    startTime: paragraph.startTime,
                    endTime: item.endTime,
                    text: append(cleaned, to: paragraph.text),
                    speakerName: paragraph.speakerName, speakerID: paragraph.speakerID
                )
            }
        }
        if let current { result.append(current) }
        return result
    }

    private static func append(_ next: String, to text: String) -> String {
        guard let first = next.unicodeScalars.first,
              !CharacterSet.punctuationCharacters.contains(first) else {
            return text + next
        }
        return text + " " + next
    }
}
