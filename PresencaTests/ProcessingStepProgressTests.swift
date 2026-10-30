import Testing
import Foundation
@testable import Prometheus

struct ProcessingStepProgressTests {
    @Test func oldCallbacksCannotWriteIntoAnotherMeetingOrRetry() {
        let id = UUID(), generation = UUID()
        #expect(ProcessingFeedbackPolicy.accepts(recordingID: id, generation: generation,
            liveRecordingID: id, currentGeneration: generation, isActive: true))
        #expect(!ProcessingFeedbackPolicy.accepts(recordingID: id, generation: generation,
            liveRecordingID: UUID(), currentGeneration: generation, isActive: true))
        #expect(!ProcessingFeedbackPolicy.accepts(recordingID: id, generation: generation,
            liveRecordingID: id, currentGeneration: UUID(), isActive: true))
        #expect(!ProcessingFeedbackPolicy.accepts(recordingID: id, generation: generation,
            liveRecordingID: id, currentGeneration: generation, isActive: false))
    }
    @Test func preparationAndSpeakersDoNotInventAPercentage() {
        #expect(ProcessingStepProgress().fraction == nil)
        #expect(ProcessingStepProgress(stage: .speakers, fraction: 0.9).fraction == nil)
        #expect(ProcessingStepProgress(stage: .preparing, fraction: 0.9).fraction == nil)
        #expect(ProcessingStepProgress().speechProgress(0.8).stage == .preparing)
        #expect(ProcessingStepProgress(stage: .speakers).speechProgress(0.8).fraction == nil)
    }

    @Test func speechProgressIsWithinTheStageNotTheWeightedPipeline() {
        let progress = ProcessingStepProgress(stage: .transcription).speechProgress(0.8)
        #expect(progress.stage == .transcription)
        #expect(progress.fraction == 0.8)
        #expect(progress.speechProgress(0.4).fraction == 0.8)
        #expect(ProcessingStepProgress(stage: .transcription).speechProgress(0.2).fraction == 0.2)
    }

    @Test func invalidTelemetryCannotBecomeAnExactPercentage() {
        let progress = ProcessingStepProgress(stage: .transcription)
        #expect(progress.speechProgress(.nan).fraction == nil)
        #expect(progress.speechProgress(.infinity).fraction == nil)
        #expect(progress.speechProgress(-0.5).fraction == 0)
        #expect(progress.speechProgress(3).fraction == 1)
    }
}
