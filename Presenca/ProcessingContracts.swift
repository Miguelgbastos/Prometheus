import Foundation

/// Contrato para providers locais. Nenhuma implementação desta primeira entrega
/// faz rede; o protocolo preserva a possibilidade de trocar a tecnologia no Mac.
protocol TranscriptionProvider: Sendable {
    func transcribe(audio: AudioAssetDescriptor, locale: Locale?) async throws -> TranscriptDraft
}

protocol DiarizationProvider: Sendable {
    func diarize(audio: AudioAssetDescriptor) async throws -> DiarizationDraft
}

protocol IntelligenceProvider: Sendable {
    func analyze(transcript: TranscriptDraft, profile: ProcessingProfile) async throws -> MeetingAnalysisDraft
}

struct AudioAssetDescriptor: Sendable, Equatable {
    let url: URL
    let duration: TimeInterval
    let format: String
}

struct TranscriptDraft: Sendable, Equatable {
    let languageIdentifier: String
    let engine: String
    let engineVersion: String
    let text: String
    let segments: [TranscriptSegmentDraft]
}

struct TranscriptSegmentDraft: Sendable, Equatable {
    let startTime: TimeInterval
    let endTime: TimeInterval
    let text: String
    let speakerID: UUID?
    let confidence: Double?
}

struct DiarizationDraft: Sendable, Equatable {
    let segments: [DiarizationSegmentDraft]
}

struct DiarizationSegmentDraft: Sendable, Equatable {
    let speakerID: UUID
    let startTime: TimeInterval
    let endTime: TimeInterval
    let confidence: Double?
}

struct MeetingAnalysisDraft: Sendable, Equatable {
    let summary: String
    let items: [MeetingAnalysisItemDraft]
}

struct MeetingAnalysisItemDraft: Sendable, Equatable {
    let kind: AnalysisItemKind
    let text: String
    let sourceTimestamp: TimeInterval?
}
