import Foundation
import FoundationModels

enum LocalIntelligenceError: LocalizedError {
    case unavailable(String)
    case unsupportedLocale(Locale)
    case emptyTranscript

    var errorDescription: String? {
        switch self {
        case .unavailable(let reason): "A inteligência local da Apple não está pronta neste iPhone: \(reason)"
        case .unsupportedLocale(let locale): "O modelo Apple local ainda não oferece análise para \(locale.identifier)."
        case .emptyTranscript: "Não há conteúdo transcrito suficiente para gerar anotações."
        }
    }
}

/// A redução hierárquica deve sempre terminar. Em uma reunião muito longa, o
/// modelo pode devolver tantos blocos quanto recebeu; nesse caso, insistir em
/// outra rodada consome recursos sem aproximar o resultado de uma síntese.
nonisolated enum MeetingAnalysisReductionPolicy {
    static let maximumSynthesisPasses = 3

    static func shouldUseDeterministicMerge(
        pass: Int,
        inputCount: Int,
        outputCount: Int
    ) -> Bool {
        pass >= maximumSynthesisPasses || outputCount >= inputCount
    }

    static func merge(_ analyses: [MeetingAnalysisDraft]) -> MeetingAnalysisDraft {
        var seenItems = Set<String>()
        let items = analyses.flatMap(\.items).filter { item in
            let normalizedText = item.text
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            let key = [item.kind.rawValue, String(item.sourceTimestamp ?? -1), normalizedText,
                item.assignee ?? "", item.organizer?.intent.rawValue ?? "", item.organizer?.dateText ?? "",
                item.organizer?.startTimeText ?? "", item.organizer?.endTimeText ?? "", item.organizer?.location ?? ""].joined(separator: "|")
            return seenItems.insert(key).inserted
        }
        let summaries = analyses.map(\.summary)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return MeetingAnalysisDraft(
            summary: summaries.joined(separator: "\n\n"),
            items: Array(items.enumerated().sorted {
                let left = MeetingAnalysisPrompt.priority($0.element.kind.rawValue)
                let right = MeetingAnalysisPrompt.priority($1.element.kind.rawValue)
                return left == right ? $0.offset < $1.offset : left < right
            }.map(\.element)),
            configuration: analyses.allSatisfy { $0.configuration == analyses.first?.configuration } ? analyses.first?.configuration : nil
        )
    }
}

/// Compatibilidade dos testes/rascunhos anteriores. O limite 12 é por chamada
/// legada, nunca um corte da análise final. O motor atual usa WorkPolicy.
nonisolated enum MeetingAnalysisOutputPolicy {
    static let maximumItemCount = 12

    static func accepts(kind: String) -> Bool {
        AnalysisItemKind(rawValue: kind) != nil
    }
}

/// Implementação local do `IntelligenceProvider`. Ela usa exclusivamente o
/// modelo de linguagem já gerenciado pelo sistema; não faz requisições de rede
/// nem envia transcrições a serviços externos.
actor AppleFoundationIntelligenceProvider: IntelligenceProvider {
    func analyze(transcript: TranscriptDraft, profile: ProcessingProfile) async throws -> MeetingAnalysisDraft {
        guard !transcript.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw LocalIntelligenceError.emptyTranscript
        }

        let configuration = await MainActor.run { UserSettingsStore.shared.configuration }
        let model = SystemLanguageModel.default
        try validate(model: model, locale: Locale(identifier: configuration.outputLanguage.rawValue))
        try validate(model: model, locale: Locale(identifier: transcript.languageIdentifier))
        let entries: [MeetingAnalysisPrompt.Entry] = transcript.segments.isEmpty
            ? [.init(timestamp: nil, text: transcript.text)]
            : transcript.segments.sorted { $0.startTime < $1.startTime }.map { .init(timestamp: $0.startTime, text: $0.text, endTime: $0.endTime, speakerID: $0.speakerID) }
        let result = try await MeetingStructuredAnalysisEngine(model: model, configuration: configuration)
            .analyze(entries: entries, context: transcript.analysisContext)
        return .init(summary: result.summary, items: result.items.compactMap { item in
            guard let kind = AnalysisItemKind(rawValue: item.kind) else { return nil }
            return .init(kind: kind, text: item.text, sourceTimestamp: item.timestamp,
                assignee: item.assignee, organizer: item.organizer)
        }, configuration: configuration)
    }

    private func validate(model: SystemLanguageModel, locale: Locale) throws {
        guard model.isAvailable else {
            let reason: String
            switch model.availability {
            case .available: reason = "o modelo não respondeu como disponível"
            case .unavailable(let unavailableReason):
                switch unavailableReason {
                case .deviceNotEligible: reason = "este aparelho não é compatível"
                case .appleIntelligenceNotEnabled: reason = "ative Apple Intelligence nos Ajustes"
                case .modelNotReady: reason = "os recursos do modelo ainda estão sendo preparados"
                @unknown default: reason = "indisponibilidade não identificada"
                }
            }
            throw LocalIntelligenceError.unavailable(reason)
        }
        guard model.supportsLocale(locale) else {
            throw LocalIntelligenceError.unsupportedLocale(locale)
        }
    }

    private func tokenBudget(for model: SystemLanguageModel, profile: ProcessingProfile) async throws -> Int {
        let instructionTokens = try await model.tokenCount(for: analysisInstructions)
        let schemaTokens = try await model.tokenCount(for: GeneratedMeetingAnalysis.generationSchema)
        let outputReserve: Int
        switch profile {
        case .efficient: outputReserve = 500
        case .balanced: outputReserve = 800
        case .quality: outputReserve = 1_100
        }
        let safetyMargin = max(256, Int(Double(model.contextSize) * 0.18))
        return max(256, model.contextSize - instructionTokens - schemaTokens - outputReserve - safetyMargin)
    }

    private func analyze(
        chunks: [FoundationAnalysisChunk],
        model: SystemLanguageModel,
        profile: ProcessingProfile,
        context: MeetingAnalysisContext? = nil
    ) async throws -> [MeetingAnalysisDraft] {
        var analyses: [MeetingAnalysisDraft] = []
        for chunk in chunks {
            analyses.append(try await generateAnalysis(for: chunk.text, model: model, profile: profile, context: context))
        }
        return analyses
    }

    private func synthesize(
        _ analyses: [MeetingAnalysisDraft],
        model: SystemLanguageModel,
        profile: ProcessingProfile,
        tokenBudget: Int,
        pass: Int = 0
    ) async throws -> MeetingAnalysisDraft {
        guard analyses.count > 1 else {
            return analyses.first ?? MeetingAnalysisDraft(summary: "", items: [])
        }
        guard pass < MeetingAnalysisReductionPolicy.maximumSynthesisPasses else {
            return MeetingAnalysisReductionPolicy.merge(analyses)
        }

        let evidence = analyses.map(\.summary)
        let batches = try await chunker.chunks(for: evidence, model: model, tokenBudget: tokenBudget)
        var reduced: [MeetingAnalysisDraft] = []
        for batch in batches {
            reduced.append(try await generateAnalysis(for: batch.text, model: model, profile: profile, synthesis: true))
        }
        let preservedItems = MeetingAnalysisReductionPolicy.merge(analyses).items
        if MeetingAnalysisReductionPolicy.shouldUseDeterministicMerge(
            pass: pass,
            inputCount: analyses.count,
            outputCount: reduced.count
        ) {
            return MeetingAnalysisDraft(summary: MeetingAnalysisReductionPolicy.merge(reduced).summary, items: preservedItems)
        }
        let consolidated = try await synthesize(
            reduced,
            model: model,
            profile: profile,
            tokenBudget: tokenBudget,
            pass: pass + 1
        )
        return MeetingAnalysisDraft(summary: consolidated.summary, items: preservedItems)
    }

    private func generateAnalysis(
        for evidence: String,
        model: SystemLanguageModel,
        profile: ProcessingProfile,
        synthesis: Bool = false,
        context: MeetingAnalysisContext? = nil
    ) async throws -> MeetingAnalysisDraft {
        let session = LanguageModelSession(model: model, instructions: analysisInstructions)
        let output = try await session.respond(
            to: MeetingAnalysisPrompt.request(evidence: evidence, synthesis: synthesis, context: context),
            generating: GeneratedMeetingAnalysis.self,
            options: GenerationOptions(samplingMode: .greedy)
        ).content

        let items = output.items.compactMap { item -> MeetingAnalysisItemDraft? in
            guard !synthesis, let match = MeetingAnalysisPrompt.match(quote: item.evidenceQuote,
                    claimedTimestamp: item.sourceTimestamp, evidence: evidence),
                  MeetingAnalysisPrompt.acceptsItem(kind: item.kind, text: item.text, quote: item.evidenceQuote,
                    timestamp: item.sourceTimestamp, evidence: evidence),
                  MeetingAnalysisOutputPolicy.accepts(kind: item.kind),
                  let kind = AnalysisItemKind(rawValue: item.kind),
                  !item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return nil
            }
            return MeetingAnalysisItemDraft(
                kind: kind,
                text: item.text,
                sourceTimestamp: match.timestamp,
                assignee: MeetingAnalysisPrompt.verifiedAssignee(item.assignee, quote: item.evidenceQuote),
                organizer: .make(intent: item.organizerIntent, kind: item.kind, quote: item.evidenceQuote,
                    dateText: item.dateText, startTimeText: item.startTimeText, endTimeText: item.endTimeText,
                    location: item.location, context: context)
            )
        }
        return MeetingAnalysisDraft(summary: output.summary, items: items)
    }

    private var analysisInstructions: String {
        MeetingAnalysisPrompt.instructions
    }
}

private struct FoundationAnalysisChunk: Sendable, Equatable {
    let text: String
}

/// Divide antes da geração usando contagem real de tokens do modelo, evitando
/// a suposição incorreta de que caracteres equivalem a tokens.
private struct FoundationTranscriptChunker {
    func chunks(
        for transcript: TranscriptDraft,
        model: SystemLanguageModel,
        tokenBudget: Int
    ) async throws -> [FoundationAnalysisChunk] {
        let evidence: [MeetingAnalysisPrompt.Entry] = transcript.segments.isEmpty
            ? [.init(timestamp: nil, text: transcript.text)]
            : transcript.segments.sorted(by: { $0.startTime < $1.startTime }).map {
                .init(timestamp: $0.startTime, text: $0.text)
            }
        return try await MeetingAnalysisPrompt.chunks(entries: evidence, budget: tokenBudget) {
            try await model.tokenCount(for: $0)
        }.map { FoundationAnalysisChunk(text: $0) }
    }

    func chunks(
        for evidence: [String],
        model: SystemLanguageModel,
        tokenBudget: Int
    ) async throws -> [FoundationAnalysisChunk] {
        try await MeetingAnalysisPrompt.chunks(entries: evidence.map { .init(timestamp: nil, text: $0) }, budget: tokenBudget) {
            try await model.tokenCount(for: $0)
        }.map { FoundationAnalysisChunk(text: $0) }
    }
}

private extension AppleFoundationIntelligenceProvider {
    nonisolated static var chunker: FoundationTranscriptChunker { FoundationTranscriptChunker() }
}

private extension AppleFoundationIntelligenceProvider {
    var chunker: FoundationTranscriptChunker { Self.chunker }
}

@Generable
private struct GeneratedMeetingAnalysis: Sendable {
    @Guide(description: "Resumo objetivo do conteúdo evidenciado, em português.")
    var summary: String
    @Guide(
        description: "No máximo 12 itens, apenas dos tipos keyPoint, topic, decision, actionItem ou followUp e sempre apoiados pela evidência.",
        .maximumCount(MeetingAnalysisOutputPolicy.maximumItemCount)
    )
    var items: [GeneratedMeetingAnalysisItem]
}

@Generable
private struct GeneratedMeetingAnalysisItem: Sendable {
    @Guide(
        description: "Um dos valores exatos: keyPoint, topic, decision, actionItem ou followUp.",
        .anyOf(["keyPoint", "topic", "decision", "actionItem", "followUp"])
    )
    var kind: String
    @Guide(description: "Texto objetivo, apoiado exclusivamente pela evidência.")
    var text: String
    @Guide(description: "Citação curta e literal do trecho no timestamp indicado; não parafrasear.")
    var evidenceQuote: String
    @Guide(description: "Nome explícito do responsável, copiado da citação; nulo se desconhecido. Não identificar eu/você por voz.")
    var assignee: String?
    @Guide(description: "task: ação de trabalho; event: encontro combinado; none: não há compromisso futuro.", .anyOf(["none", "task", "event"]))
    var organizerIntent: String
    @Guide(description: "Data/prazo literal da citação, como amanhã ou 23/10/2026; nulo se ausente.")
    var dateText: String?
    @Guide(description: "Horário inicial literal da citação, como às 15h; nulo se ausente.")
    var startTimeText: String?
    @Guide(description: "Horário final literal da citação; nulo se ausente.")
    var endTimeText: String?
    @Guide(description: "Local literal da citação; nulo se ausente.")
    var location: String?
    @Guide(description: "Timestamp em segundos que existe na evidência, ou nulo quando não houver um timestamp verificável.")
    var sourceTimestamp: Double?
}
