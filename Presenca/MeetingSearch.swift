import Foundation

/// Dados mínimos para pesquisar uma reunião sem expor o modelo SwiftData às
/// regras puras de apresentação e teste.
nonisolated struct MeetingSearchSnapshot: Equatable, Sendable {
    struct TranscriptExcerpt: Equatable, Sendable {
        let text: String
        let startTime: TimeInterval?

        init(text: String, startTime: TimeInterval? = nil) {
            self.text = text
            self.startTime = startTime
        }
    }

    let title: String
    let notes: String
    let summaries: [String]
    let transcriptExcerpts: [TranscriptExcerpt]

    init(
        title: String,
        notes: String,
        summaries: [String],
        transcriptExcerpts: [TranscriptExcerpt]
    ) {
        self.title = title
        self.notes = notes
        self.summaries = summaries
        self.transcriptExcerpts = transcriptExcerpts
    }
}

nonisolated enum MeetingSearchMatchSource: String, Equatable, Sendable {
    case title
    case notes
    case summary
    case transcript

    var title: String {
        switch self {
        case .title: "Título"
        case .notes: "Nota"
        case .summary: "Resumo"
        case .transcript: "Transcrição"
        }
    }
}

nonisolated struct MeetingSearchMatch: Equatable, Sendable {
    let source: MeetingSearchMatchSource
    let excerpt: String
    let sourceTimestamp: TimeInterval?
}

nonisolated enum MeetingSearchPolicy {
    /// Pesquisa somente dados já persistidos no aparelho. A prioridade evita
    /// resultados ambíguos: título e notas representam a intenção explícita
    /// da pessoa, depois vêm resumo e evidência da transcrição.
    static func firstMatch(
        in snapshot: MeetingSearchSnapshot,
        query: String
    ) -> MeetingSearchMatch? {
        let normalizedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedQuery.isEmpty else { return nil }

        if let match = match(in: snapshot.title, query: normalizedQuery, source: .title) {
            return match
        }
        if let match = match(in: snapshot.notes, query: normalizedQuery, source: .notes) {
            return match
        }
        for summary in snapshot.summaries {
            if let match = match(in: summary, query: normalizedQuery, source: .summary) {
                return match
            }
        }
        for transcript in snapshot.transcriptExcerpts {
            if let match = match(
                in: transcript.text,
                query: normalizedQuery,
                source: .transcript,
                timestamp: transcript.startTime
            ) {
                return match
            }
        }
        return nil
    }

    private static func match(
        in text: String,
        query: String,
        source: MeetingSearchMatchSource,
        timestamp: TimeInterval? = nil
    ) -> MeetingSearchMatch? {
        guard let range = text.range(
            of: query,
            options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
        ) else { return nil }
        return MeetingSearchMatch(
            source: source,
            excerpt: excerpt(from: text, match: range),
            sourceTimestamp: timestamp
        )
    }

    private static func excerpt(from text: String, match: Range<String.Index>) -> String {
        let maximumLeadingCharacters = 68
        let maximumTrailingCharacters = 108
        let leading = String(text[..<match.lowerBound])
        let trailing = String(text[match.upperBound...])
        let clippedLeading = String(leading.suffix(maximumLeadingCharacters))
        let clippedTrailing = String(trailing.prefix(maximumTrailingCharacters))
        let prefix = leading.count > clippedLeading.count ? "…" : ""
        let suffix = trailing.count > clippedTrailing.count ? "…" : ""
        return "\(prefix)\(clippedLeading)\(text[match])\(clippedTrailing)\(suffix)"
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Define a posição inicial do reprodutor quando a pessoa chega à reunião a
/// partir de uma evidência da transcrição. O salto nunca inicia o áudio.
nonisolated enum SearchPlaybackPositionPolicy {
    static func position(
        for transcriptTimestamp: TimeInterval?,
        duration: TimeInterval
    ) -> TimeInterval? {
        guard let transcriptTimestamp else { return nil }
        return min(max(0, transcriptTimestamp), max(0, duration))
    }
}
