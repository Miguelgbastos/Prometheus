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
        do {
            let draft = try await AppleFoundationIntelligenceProvider().analyze(
                transcript: TranscriptDraft(
                    languageIdentifier: transcript.languageIdentifier,
                    engine: transcript.engine,
                    engineVersion: transcript.engineVersion,
                    text: transcript.text,
                    segments: transcript.segments.map {
                        TranscriptSegmentDraft(
                            startTime: $0.startTime,
                            endTime: $0.endTime,
                            text: $0.text,
                            speakerID: $0.speakerID,
                            confidence: $0.confidence
                        )
                    }
                ),
                profile: profile
            )

            let evidenceTimestamps = transcript.segments.isEmpty
                ? [0]
                : transcript.segments.map(\.startTime)
            let evaluation = MeetingAnalysisQualityPolicy.evaluate(
                draft,
                evidenceTimestamps: evidenceTimestamps,
                audioDuration: recording.duration
            )
            guard evaluation.hasUsableSummary else {
                state = .failed("O modelo não gerou um resumo local utilizável. Tente novamente.")
                return
            }

            let analysis = MeetingAnalysis(
                summary: evaluation.draft.summary,
                sourceTranscriptID: transcript.id
            )
            analysis.recording = recording
            recording.analyses.append(analysis)
            modelContext.insert(analysis)
            for itemDraft in evaluation.draft.items {
                let item = AnalysisItem(
                    kind: itemDraft.kind,
                    text: itemDraft.text,
                    sourceTimestamp: itemDraft.sourceTimestamp
                )
                item.analysis = analysis
                analysis.items.append(item)
                modelContext.insert(item)
            }

            if let activeResult = recording.processingJobs
                .flatMap(\.results)
                .first(where: { $0.id == recording.activeResultID }) {
                activeResult.summary = evaluation.draft.summary
                activeResult.intelligenceEngineVersion = "Apple Foundation Models"
            }
            try modelContext.save()
            state = .completed
        } catch {
            state = .failed(error.localizedDescription)
        }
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
