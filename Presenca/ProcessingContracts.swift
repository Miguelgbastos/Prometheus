import Foundation

/// Contrato para providers locais. Nenhuma implementação desta primeira entrega
/// faz rede; o protocolo preserva a possibilidade de trocar a tecnologia no Mac.
protocol TranscriptionProvider: Sendable {
    func transcribe(audio: AudioAssetDescriptor, locale: Locale?) async throws -> TranscriptDraft
}

/// Identifica a implementação usada em métricas técnicas, sem carregar dados
/// da reunião. Mantém os relatórios comparáveis quando o provider evoluir.
nonisolated struct DiarizationProviderDescriptor: Sendable, Equatable, Codable {
    let name: String
    let version: String
}

protocol DiarizationProvider: Sendable {
    var descriptor: DiarizationProviderDescriptor { get }
    func diarize(audio: AudioAssetDescriptor) async throws -> DiarizationDraft
}

nonisolated protocol IntelligenceProvider: Sendable {
    func analyze(transcript: TranscriptDraft, profile: ProcessingProfile) async throws -> MeetingAnalysisDraft
}

nonisolated struct AudioAssetDescriptor: Sendable, Equatable {
    let url: URL
    let duration: TimeInterval
    let format: String
}

nonisolated struct TranscriptDraft: Sendable, Equatable {
    let languageIdentifier: String
    let engine: String
    let engineVersion: String
    let text: String
    let segments: [TranscriptSegmentDraft]
    var analysisContext: MeetingAnalysisContext? = nil
}

nonisolated struct TranscriptSegmentDraft: Sendable, Equatable, Codable {
    let startTime: TimeInterval
    let endTime: TimeInterval
    let text: String
    let speakerID: UUID?
    let confidence: Double?
}

nonisolated struct DiarizationDraft: Sendable, Equatable, Codable {
    let segments: [DiarizationSegmentDraft]
}

nonisolated struct DiarizationSegmentDraft: Sendable, Equatable, Codable {
    let speakerID: UUID
    let startTime: TimeInterval
    let endTime: TimeInterval
    let confidence: Double?
}

nonisolated struct MeetingAnalysisDraft: Sendable, Equatable {
    let summary: String
    let items: [MeetingAnalysisItemDraft]
    var configuration: MeetingAnalysisConfiguration? = nil
}

nonisolated struct MeetingAnalysisItemDraft: Sendable, Equatable {
    let kind: AnalysisItemKind
    let text: String
    let sourceTimestamp: TimeInterval?
    var assignee: String? = nil
    var organizer: MeetingOrganizerMetadata? = nil
}
