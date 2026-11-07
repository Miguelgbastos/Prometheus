import Foundation
import FoundationModels
import Observation
import OSLog

enum MacRefinementProfile: String, CaseIterable, Identifiable, Sendable {
    case efficient
    case balanced
    case quality

    var id: String { rawValue }

    var title: String {
        switch self {
        case .efficient: "Eficiente"
        case .balanced: "Equilibrado"
        case .quality: "Qualidade"
        }
    }
}

enum MacRefinementError: LocalizedError {
    case unavailable(String)
    case unsupportedLocale(String)
    case emptyTranscript
    case invalidOutput

    var errorDescription: String? {
        switch self {
        case let .unavailable(reason): "A inteligência local da Apple não está pronta neste Mac: \(reason)"
        case let .unsupportedLocale(locale): "O modelo Apple local ainda não oferece análise para \(locale)."
        case .emptyTranscript: "Não há conteúdo transcrito suficiente para gerar um resultado refinado."
        case .invalidOutput: "O modelo produziu um resumo que não passou na validação da evidência. A transcrição e as vozes foram preservadas. A revisão automática desta etapa foi pausada; você pode tentar novamente."
        }
    }
}

/// Gera resultado estruturado da transcrição salva, manualmente ou pela fila
/// automática autorizada. Não lê áudio nem cria tarefas/eventos no sistema.
nonisolated protocol MacMeetingAnalyzing: Sendable {
    func refine(transcript: CloudTranscript, profile: MacRefinementProfile) async throws -> CloudMeetingAnalysis
    func repairSummary(_ analysis: CloudMeetingAnalysis, transcript: CloudTranscript, profile: MacRefinementProfile) async throws -> CloudMeetingAnalysis
    func refine(transcript: CloudTranscript, profile: MacRefinementProfile, context: MeetingAnalysisContext?) async throws -> CloudMeetingAnalysis
}

extension MacMeetingAnalyzing {
    func repairSummary(_ analysis: CloudMeetingAnalysis, transcript: CloudTranscript, profile: MacRefinementProfile) async throws -> CloudMeetingAnalysis {
        try await refine(transcript: transcript, profile: profile)
    }
    func refine(transcript: CloudTranscript, profile: MacRefinementProfile, context: MeetingAnalysisContext?) async throws -> CloudMeetingAnalysis {
        try await refine(transcript: transcript, profile: profile)
    }
}

actor MacRefinementEngine: MacMeetingAnalyzing {
    /// Somente sondas opt-in com fixtures; nil na aplicação normal.
    private let inspectCandidates: (@Sendable ([String]) -> Void)?
    init(inspectCandidates: (@Sendable ([String]) -> Void)? = nil) { self.inspectCandidates = inspectCandidates }
    func refine(transcript: CloudTranscript, profile: MacRefinementProfile) async throws -> CloudMeetingAnalysis {
        try await refine(transcript: transcript, profile: profile, context: nil)
    }

    func refine(transcript: CloudTranscript, profile: MacRefinementProfile, context: MeetingAnalysisContext?) async throws -> CloudMeetingAnalysis {
        guard !transcript.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MacRefinementError.emptyTranscript
        }

        let configuration = await MainActor.run { UserSettingsStore.shared.configuration }
        let model = SystemLanguageModel.default
        try validate(model: model, localeIdentifier: configuration.outputLanguage.rawValue)
        try validate(model: model, localeIdentifier: transcript.languageIdentifier)
        let entries: [MeetingAnalysisPrompt.Entry] = transcript.segments.isEmpty
            ? [.init(timestamp: nil, text: transcript.text)]
            : transcript.segments.sorted { $0.startTime < $1.startTime }.map { .init(timestamp: $0.startTime, text: $0.text, endTime: $0.endTime, speakerID: $0.speakerID) }
        let logger = Logger(subsystem: "com.miguelbastos.prometheus", category: "meeting-analysis")
        let inspection = inspectCandidates
        let draft = try await MeetingStructuredAnalysisEngine(model: model, configuration: configuration, inspect: { values in
            inspection?(values)
            // Nenhuma citação, nome ou conteúdo da reunião nos logs normais.
            for phase in values where phase.hasPrefix("PHASE") { logger.info("\(phase, privacy: .public)") }
        })
            .analyze(entries: entries, context: context)
        let timestamps = transcript.segments.map(\.startTime)
        var validItems: [MeetingStructuredItem] = []
        for item in draft.items {
            let requiresAnchor = item.kind == "decision" || item.kind == "actionItem" || item.kind == "followUp"
            let timestamp = validTimestamp(
                item.timestamp,
                candidates: timestamps,
                duration: transcript.segments.map(\.endTime).max() ?? 0
            )
            guard !requiresAnchor || timestamp != nil else { continue }
            var anchored = item
            anchored.timestamp = timestamp
            validItems.append(anchored)
        }

        return CloudMeetingAnalysis(
            id: UUID(),
            summary: draft.summary,
            items: validItems.map {
                CloudAnalysisItem(
                    id: UUID(),
                    kind: $0.kind,
                    text: $0.text,
                    sourceTimestamp: $0.timestamp,
                    assignee: $0.assignee,
                    dueDate: nil,
                    organizer: $0.organizer
                )
            },
            configuration: configuration
        )
    }

    func repairSummary(_ analysis: CloudMeetingAnalysis, transcript: CloudTranscript, profile: MacRefinementProfile) async throws -> CloudMeetingAnalysis {
        guard analysis.hasValidItems(for: transcript, duration: transcript.segments.map(\.endTime).max() ?? 0),
              !analysis.items.isEmpty else { return try await refine(transcript: transcript, profile: profile) }
        let configuration = analysis.configuration ?? .init()
        let model = SystemLanguageModel.default
        try validate(model: model, localeIdentifier: configuration.outputLanguage.rawValue)
        try validate(model: model, localeIdentifier: transcript.languageIdentifier)
        let summary = try await MeetingStructuredAnalysisEngine(model: model, configuration: configuration)
            .repairSummary(from: analysis.items.map(\.text))
        return .init(id: UUID(), summary: summary, items: analysis.items, configuration: configuration)
    }

    private func validate(model: SystemLanguageModel, localeIdentifier: String) throws {
        guard model.isAvailable else {
            let reason: String
            switch model.availability {
            case .available: reason = "o modelo não respondeu como disponível"
            case let .unavailable(unavailableReason):
                switch unavailableReason {
                case .deviceNotEligible: reason = "este Mac não é compatível"
                case .appleIntelligenceNotEnabled: reason = "ative Apple Intelligence nos Ajustes do Sistema"
                case .modelNotReady: reason = "os recursos do modelo ainda estão sendo preparados"
                @unknown default: reason = "indisponibilidade não identificada"
                }
            }
            throw MacRefinementError.unavailable(reason)
        }
        guard model.supportsLocale(Locale(identifier: localeIdentifier)) else {
            throw MacRefinementError.unsupportedLocale(localeIdentifier)
        }
    }

    private func tokenBudget(for model: SystemLanguageModel, profile: MacRefinementProfile) async throws -> Int {
        let instructionCount = try await model.tokenCount(for: self.instructions)
        let schema = try await model.tokenCount(for: MacGeneratedAnalysis.generationSchema)
        let reserve: Int
        switch profile {
        case .efficient: reserve = 500
        case .balanced: reserve = 800
        case .quality: reserve = 1_100
        }
        return max(256, model.contextSize - instructionCount - schema - reserve - 512)
    }

    private func chunks(
        for transcript: CloudTranscript,
        model: SystemLanguageModel,
        tokenBudget: Int
    ) async throws -> [String] {
        let evidence: [MeetingAnalysisPrompt.Entry] = transcript.segments.isEmpty
            ? [.init(timestamp: nil, text: transcript.text)]
            : transcript.segments.sorted { $0.startTime < $1.startTime }.map {
                .init(timestamp: $0.startTime, text: $0.text)
            }
        return try await MeetingAnalysisPrompt.chunks(entries: evidence, budget: tokenBudget) {
            try await model.tokenCount(for: $0)
        }
    }

    private func generate(for evidence: String, model: SystemLanguageModel, synthesis: Bool = false,
                          context: MeetingAnalysisContext? = nil) async throws -> MacGeneratedAnalysis {
        let session = LanguageModelSession(model: model, instructions: instructions)
        var output = try await session.respond(
            to: MeetingAnalysisPrompt.request(evidence: evidence, synthesis: synthesis, context: context),
            generating: MacGeneratedAnalysis.self, options: GenerationOptions(samplingMode: .greedy)
        ).content
        inspectCandidates?(output.items.map { "\($0.kind) @ \($0.sourceTimestamp ?? -1): \($0.text) | citação: \($0.evidenceQuote)" })
        output.items = output.items.compactMap { item in
            guard !synthesis, let match = MeetingAnalysisPrompt.match(quote: item.evidenceQuote,
                    claimedTimestamp: item.sourceTimestamp, evidence: evidence),
                  MeetingAnalysisPrompt.acceptsItem(kind: item.kind, text: item.text, quote: item.evidenceQuote,
                    timestamp: item.sourceTimestamp, evidence: evidence) else { return nil }
            var result = item
            result.sourceTimestamp = match.timestamp
            result.assignee = MeetingAnalysisPrompt.verifiedAssignee(item.assignee, quote: item.evidenceQuote)
            return result
        }
        return output
    }

    private func consolidate(_ partials: [MacGeneratedAnalysis], model: SystemLanguageModel,
                             budget: Int, pass: Int = 0) async throws -> MacGeneratedAnalysis {
        let preserved = merge(partials)
        guard partials.count > 1, pass < 3 else { return preserved }
        let chunks = try await MeetingAnalysisPrompt.chunks(entries: partials.map {
            .init(timestamp: nil, text: $0.summary)
        }, budget: budget) { try await model.tokenCount(for: $0) }
        var summaries: [MacGeneratedAnalysis] = []
        for chunk in chunks { summaries.append(try await generate(for: chunk, model: model, synthesis: true)) }
        let summary: String
        if summaries.count >= partials.count { summary = merge(summaries).summary }
        else { summary = try await consolidate(summaries, model: model, budget: budget, pass: pass + 1).summary }
        return MacGeneratedAnalysis(summary: summary, items: preserved.items)
    }

    private func merge(_ partials: [MacGeneratedAnalysis]) -> MacGeneratedAnalysis {
        var seen = Set<String>()
        let items = partials.flatMap(\.items).filter { item in
            let key = "\(item.kind)|\(item.sourceTimestamp ?? -1)|\(item.text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current))"
            return !item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && ["keyPoint", "topic", "decision", "actionItem", "followUp"].contains(item.kind)
                && seen.insert(key).inserted
        }
        let summary = partials.map(\.summary)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
        let prioritized = items.enumerated().sorted {
            let left = MeetingAnalysisPrompt.priority($0.element.kind)
            let right = MeetingAnalysisPrompt.priority($1.element.kind)
            return left == right ? $0.offset < $1.offset : left < right
        }.map(\.element)
        return MacGeneratedAnalysis(summary: summary, items: Array(prioritized))
    }

    private func validTimestamp(_ timestamp: TimeInterval?, candidates: [TimeInterval], duration: TimeInterval) -> TimeInterval? {
        guard let timestamp,
              timestamp.isFinite,
              timestamp >= 0,
              timestamp <= duration,
              let nearest = candidates.min(by: { abs($0 - timestamp) < abs($1 - timestamp) }),
              abs(nearest - timestamp) <= 1.5 else { return nil }
        return nearest
    }

    private var instructions: String {
        MeetingAnalysisPrompt.instructions
    }
}

@Generable
private struct MacGeneratedAnalysis: Sendable {
    @Guide(description: "Resumo objetivo da reunião, em português.")
    var summary: String
    @Guide(description: "No máximo 12 itens, apenas apoiados pela evidência.", .maximumCount(12))
    var items: [MacGeneratedItem]
}

@Generable
private struct MacGeneratedItem: Sendable {
    @Guide(description: "Um de: keyPoint, topic, decision, actionItem ou followUp.", .anyOf(["keyPoint", "topic", "decision", "actionItem", "followUp"]))
    var kind: String
    @Guide(description: "Texto objetivo sustentado pela evidência.")
    var text: String
    @Guide(description: "Citação curta e literal do trecho no timestamp indicado; não parafrasear.")
    var evidenceQuote: String
    @Guide(description: "Timestamp em segundos presente na evidência, ou nulo.")
    var sourceTimestamp: Double?
    @Guide(description: "Nome explícito do responsável, copiado da citação; nulo se desconhecido. Não identificar eu/você por voz.")
    var assignee: String? = nil
    @Guide(description: "task: ação de trabalho; event: encontro combinado; none: não há compromisso futuro.", .anyOf(["none", "task", "event"]))
    var organizerIntent: String = "none"
    @Guide(description: "Data/prazo literal da citação, como amanhã ou 23/10/2026; nulo se ausente.")
    var dateText: String? = nil
    @Guide(description: "Horário inicial literal da citação, como às 15h; nulo se ausente.")
    var startTimeText: String? = nil
    @Guide(description: "Horário final literal da citação; nulo se ausente.")
    var endTimeText: String? = nil
    @Guide(description: "Local literal da citação; nulo se ausente.")
    var location: String? = nil
}
