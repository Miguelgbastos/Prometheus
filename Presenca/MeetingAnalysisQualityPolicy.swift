import Foundation

/// Resultado de uma avaliação determinística da saída do modelo. Não tenta
/// inferir se o texto é verdadeiro; garante apenas que o que o Prometheus
/// apresenta como decisão, tarefa ou acompanhamento tem uma âncora verificável
/// na transcrição local.
nonisolated struct MeetingAnalysisEvaluation: Equatable, Sendable {
    let draft: MeetingAnalysisDraft
    let discardedItemCount: Int

    var hasUsableSummary: Bool {
        !draft.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

nonisolated enum MeetingAnalysisQualityPolicy {
    static func evaluate(
        _ draft: MeetingAnalysisDraft,
        evidenceTimestamps: [TimeInterval],
        audioDuration: TimeInterval
    ) -> MeetingAnalysisEvaluation {
        var seenItems = Set<String>()
        var acceptedItems: [MeetingAnalysisItemDraft] = []
        var discardedItemCount = 0

        for item in draft.items {
            let text = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else {
                discardedItemCount += 1
                continue
            }

            let timestamp = MeetingAnalysisEvidencePolicy.validTimestamp(
                item.sourceTimestamp,
                evidenceTimestamps: evidenceTimestamps,
                audioDuration: audioDuration
            )

            // Decisões e compromissos são os itens de maior consequência.
            // Sem um ponto de reprodução verificável, não os apresentamos
            // como uma anotação confiável da reunião.
            guard !requiresEvidenceAnchor(item.kind) || timestamp != nil else {
                discardedItemCount += 1
                continue
            }

            let key = "\(item.kind.rawValue)\u{0}\(normalized(text))"
            guard seenItems.insert(key).inserted else {
                discardedItemCount += 1
                continue
            }

            acceptedItems.append(
                MeetingAnalysisItemDraft(
                    kind: item.kind,
                    text: text,
                    sourceTimestamp: timestamp
                )
            )
        }

        return MeetingAnalysisEvaluation(
            draft: MeetingAnalysisDraft(
                summary: draft.summary.trimmingCharacters(in: .whitespacesAndNewlines),
                items: acceptedItems
            ),
            discardedItemCount: discardedItemCount
        )
    }

    private static func requiresEvidenceAnchor(_ kind: AnalysisItemKind) -> Bool {
        switch kind {
        case .decision, .actionItem, .followUp:
            true
        case .keyPoint, .topic:
            false
        }
    }

    private static func normalized(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }
}
