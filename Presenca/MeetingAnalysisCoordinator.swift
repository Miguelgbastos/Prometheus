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

            let analysis = MeetingAnalysis(summary: draft.summary, sourceTranscriptID: transcript.id)
            analysis.recording = recording
            recording.analyses.append(analysis)
            modelContext.insert(analysis)
            for itemDraft in draft.items {
                let item = AnalysisItem(
                    kind: itemDraft.kind,
                    text: itemDraft.text,
                    sourceTimestamp: MeetingAnalysisEvidencePolicy.validTimestamp(
                        itemDraft.sourceTimestamp,
                        audioDuration: recording.duration
                    )
                )
                item.analysis = analysis
                analysis.items.append(item)
                modelContext.insert(item)
            }

            if let activeResult = recording.processingJobs
                .flatMap(\.results)
                .first(where: { $0.id == recording.activeResultID }) {
                activeResult.summary = draft.summary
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
/// reunião (por exemplo, uma data). Um link de reprodução só é mostrado para
/// evidência que a gravação realmente contém.
enum MeetingAnalysisEvidencePolicy {
    nonisolated static func validTimestamp(
        _ timestamp: TimeInterval?,
        audioDuration: TimeInterval
    ) -> TimeInterval? {
        guard let timestamp,
              timestamp.isFinite,
              timestamp >= 0,
              timestamp <= audioDuration else {
            return nil
        }
        return timestamp
    }
}
