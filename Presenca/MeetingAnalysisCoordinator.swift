import Foundation
import SwiftData

@MainActor
@Observable
final class MeetingAnalysisCoordinator {
    enum State: Equatable {
        case idle
        case analyzing
        case completed
        case failed(String)
    }

    private(set) var state: State = .idle
    private let provider: any IntelligenceProvider

    init(provider: any IntelligenceProvider = AppleFoundationIntelligenceProvider()) {
        self.provider = provider
    }

    func analyze(recording: Recording, in modelContext: ModelContext, profile: ProcessingProfile) async {
        guard state != .analyzing else { return }
        guard let transcript = recording.transcripts.max(by: { $0.createdAt < $1.createdAt }) else {
            state = .failed("Conclua uma transcrição local antes de gerar anotações.")
            return
        }
        guard TranscriptionQualityPolicy.isUsable(
            text: transcript.text,
            segmentCount: transcript.segments.count,
            audioDuration: recording.duration
        ) else {
            state = .failed("A transcrição disponível está incompleta para esta duração de áudio. Processe novamente antes de gerar anotações.")
            return
        }

        state = .analyzing
        let sourceID = transcript.id
        let source = snapshot(transcript, recording: recording)
        let sourceDuration = recording.duration
        do {
            let draft = try await provider.analyze(transcript: source, profile: profile)
            try Task.checkCancellation()
            // O await permite reprocessamento, revisão de falantes e exclusão.
            // Nunca lê um modelo antigo/fault nem aplica o resumo à nova versão.
            guard recording.modelContext === modelContext, recording.state == .completed,
                  try !RecordingDeletionJournal.markerExists(recording.id),
                  let current = recording.transcripts.max(by: { $0.createdAt < $1.createdAt }),
                  current.id == sourceID, snapshot(current, recording: recording) == source,
                  recording.duration == sourceDuration else {
                state = .failed("A transcrição mudou durante a análise. Gere as anotações novamente para a versão atual.")
                return
            }

            let evidenceTimestamps = source.segments.isEmpty
                ? [0]
                : source.segments.map(\.startTime)
            let evaluation = MeetingAnalysisQualityPolicy.evaluate(
                draft,
                evidenceTimestamps: evidenceTimestamps,
                audioDuration: sourceDuration
            )
            guard evaluation.hasUsableSummary else {
                state = .failed("O modelo não gerou um resumo local utilizável. Tente novamente.")
                return
            }

            let analysis = MeetingAnalysis(
                summary: evaluation.draft.summary,
                sourceTranscriptID: sourceID
            )
            analysis.configurationData = try evaluation.draft.configuration.map { try JSONEncoder().encode($0) }
            analysis.recording = recording
            recording.analyses.append(analysis)
            modelContext.insert(analysis)
            for itemDraft in evaluation.draft.items {
                let item = AnalysisItem(
                    kind: itemDraft.kind,
                    text: itemDraft.text,
                    sourceTimestamp: itemDraft.sourceTimestamp,
                    assignee: itemDraft.assignee
                )
                item.analysis = analysis
                item.organizerData = try itemDraft.organizer.map { try JSONEncoder.prometheusCloudEncoder.encode($0) }
                analysis.items.append(item)
                modelContext.insert(item)
            }

            let activeResult = recording.processingJobs
                .flatMap(\.results)
                .first(where: {
                    $0.id == recording.activeResultID && $0.sourceTranscriptID == sourceID && $0.macTranscriptionData == nil
                })
            let previousSummary = activeResult?.summary
            let previousEngine = activeResult?.intelligenceEngineVersion
            if let activeResult {
                activeResult.summary = evaluation.draft.summary
                activeResult.intelligenceEngineVersion = "Apple Foundation Models / \(MeetingAnalysisPrompt.version) / \(evaluation.draft.configuration?.versionTag ?? "legacy")"
            }
            do { try modelContext.save() }
            catch {
                if let activeResult, let previousSummary {
                    activeResult.summary = previousSummary
                    activeResult.intelligenceEngineVersion = previousEngine
                }
                recording.analyses.removeAll { $0.id == analysis.id }
                modelContext.delete(analysis)
                throw error
            }
            state = .completed
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    private func snapshot(_ transcript: Transcript, recording: Recording) -> TranscriptDraft {
        TranscriptDraft(languageIdentifier: transcript.languageIdentifier, engine: transcript.engine,
            engineVersion: transcript.engineVersion, text: transcript.text,
            segments: transcript.segments.sorted { $0.startTime < $1.startTime }.map {
                TranscriptSegmentDraft(startTime: $0.startTime, endTime: $0.endTime, text: $0.text,
                    speakerID: $0.speakerID, confidence: $0.confidence)
            }, analysisContext: recording.captureTimeZoneIdentifier.map {
                .init(recordedAt: recording.startedAt ?? recording.createdAt, timeZoneIdentifier: $0)
            })
    }
}

/// O modelo pode ocasionalmente devolver um valor que não é um segundo da
/// reunião (por exemplo, uma data), ou um instante que não estava entre as
/// evidências entregues a ele. Um link de reprodução só é mostrado quando ele
/// pode ser ancorado em um trecho real da transcrição.
enum MeetingAnalysisEvidencePolicy {
    nonisolated static let timestampTolerance: TimeInterval = 1.5

    nonisolated static func validTimestamp(
        _ timestamp: TimeInterval?,
        evidenceTimestamps: [TimeInterval],
        audioDuration: TimeInterval
    ) -> TimeInterval? {
        guard let timestamp,
              timestamp.isFinite,
              timestamp >= 0,
              timestamp <= audioDuration else {
            return nil
        }

        let candidates = evidenceTimestamps
            .filter { $0.isFinite && $0 >= 0 && $0 <= audioDuration }
            .sorted()
        guard let nearest = candidates.min(by: {
            abs($0 - timestamp) < abs($1 - timestamp)
        }), abs(nearest - timestamp) <= timestampTolerance else {
            return nil
        }
        return nearest
    }
}
