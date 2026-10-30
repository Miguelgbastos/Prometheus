import Foundation
import FluidAudio
import CoreMedia
import Speech
import SwiftData
import Testing
@testable import Prometheus

struct ChunkedTranscriptionTests {
    @Test func fortyMinuteRecordingIsSplitIntoFortyOneBoundedChunks() throws {
        let chunks = TranscriptionChunkingPolicy.default.chunks(for: 40 * 60 + 16)

        #expect(chunks.count == 41)
        #expect(chunks[0] == TranscriptionChunk(index: 0, audioStart: 0, contentStart: 0, end: 60))
        #expect(chunks[1] == TranscriptionChunk(index: 1, audioStart: 58, contentStart: 60, end: 120))
        #expect(chunks[40] == TranscriptionChunk(index: 40, audioStart: 2_398, contentStart: 2_400, end: 2_416))
        #expect(chunks.allSatisfy { $0.duration <= 62 })
    }

    @Test func mergeRemovesRepeatedWordsFromTheOverlap() {
        let merged = TranscriptChunkMerger.merge(
            [
                .init(text: "Vamos decidir hoje", segments: []),
                .init(text: "decidir hoje o prazo", segments: [])
            ],
            audioDuration: 120
        )

        #expect(merged.text == "Vamos decidir hoje o prazo")
    }

    @Test func mergeUsesWordTimestampsToRemoveBoundaryDuplicates() {
        let repeated = TranscriptSegmentDraft(
            startTime: 59.8,
            endTime: 60.2,
            text: "prazo",
            speakerID: nil,
            confidence: 0.9
        )
        let merged = TranscriptChunkMerger.merge(
            [
                .init(text: "definir prazo", segments: [
                    .init(startTime: 58, endTime: 59, text: "definir", speakerID: nil, confidence: 0.9),
                    repeated
                ]),
                .init(text: "prazo hoje", segments: [
                    repeated,
                    .init(startTime: 60.3, endTime: 61, text: "hoje", speakerID: nil, confidence: 0.9)
                ])
            ],
            audioDuration: 120
        )

        #expect(merged.text == "definir prazo hoje")
        #expect(merged.segments.map(\.text) == ["definir", "prazo", "hoje"])
    }

    @Test func mergePreservesTextFromAChunkWithoutWordTimestamps() {
        let merged = TranscriptChunkMerger.merge(
            [
                .init(text: "primeiro", segments: [
                    .init(startTime: 0, endTime: 1, text: "primeiro", speakerID: nil, confidence: nil)
                ]),
                .init(text: "segundo trecho", segments: [])
            ],
            audioDuration: 120
        )

        #expect(merged.text == "primeiro segundo trecho")
    }

    @Test func diarizationPreservesShortResponsesFromAnotherSpeaker() {
        let first = UUID()
        let second = UUID()
        let result = DiarizationPostProcessor.smoothAndMerge([
            .init(speakerID: first, startTime: 0, endTime: 3, confidence: 0.9),
            .init(speakerID: second, startTime: 3, endTime: 3.4, confidence: 0.7),
            .init(speakerID: first, startTime: 3.4, endTime: 6, confidence: 0.9)
        ])

        #expect(result.count == 3)
        #expect(result.map(\.speakerID) == [first, second, first])
        #expect(result[0].startTime == 0)
        #expect(result[1].startTime == 3)
        #expect(result[1].endTime == 3.4)
    }

    @Test func diarizationKeepsShortSpeakerTurnSeparatedBySilence() {
        let first = UUID()
        let second = UUID()
        let result = DiarizationPostProcessor.smoothAndMerge([
            .init(speakerID: first, startTime: 0, endTime: 2, confidence: 0.9),
            .init(speakerID: second, startTime: 5, endTime: 5.4, confidence: 0.8),
            .init(speakerID: first, startTime: 8, endTime: 10, confidence: 0.9)
        ])

        #expect(result.count == 3)
        #expect(result[1].speakerID == second)
    }

    @Test func diarizationWindowOverlapPublishesEachMomentOnlyOnce() {
        let windows = DiarizationWindowingPolicy.chunks(for: 1_220)
        #expect(windows.count == 3)
        #expect(windows[1].audioStart == 580)
        #expect(windows[1].contentStart == 600)

        let speaker = UUID()
        let fromOverlap = DiarizationSegmentDraft(
            speakerID: speaker,
            startTime: 595,
            endTime: 605,
            confidence: 0.9
        )
        let retained = DiarizationWindowingPolicy.contentSegment(
            from: fromOverlap,
            in: windows[1]
        )
        #expect(retained?.startTime == 600)
        #expect(retained?.endTime == 605)
    }

    @Test func diarizationDoesNotLinkAmbiguousProfiles() {
        #expect(!DiarizationProfileMatchingPolicy.shouldLink(
            similarity: 0.91,
            runnerUpSimilarity: 0.89
        ))
        #expect(DiarizationProfileMatchingPolicy.shouldLink(
            similarity: 0.91,
            runnerUpSimilarity: 0.80
        ))
        #expect(!DiarizationProfileMatchingPolicy.shouldLink(
            similarity: 0.72,
            runnerUpSimilarity: nil
        ))
    }

    @Test func speakerSamplePrefersARepresentativeContinuousTurn() {
        let speaker = UUID()
        let other = UUID()
        let sample = SpeakerSampleSelectionPolicy.preferredSample(
            for: speaker,
            segments: [
                .init(startTime: 0, endTime: 0.7, text: "início", speakerID: speaker, confidence: 0.3),
                .init(startTime: 1, endTime: 2, text: "outra voz", speakerID: other, confidence: 0.9),
                .init(startTime: 12, endTime: 15, text: "trecho", speakerID: speaker, confidence: 0.95),
                .init(startTime: 15.1, endTime: 18, text: "representativo", speakerID: speaker, confidence: 0.95)
            ]
        )

        #expect(sample?.startTime == 12)
        #expect(sample?.duration == 6)
        #expect(sample?.text == "trecho representativo")
    }

    @Test func diarizationAlignsSpeakerClustersToWordTimestamps() {
        let first = UUID()
        let second = UUID()
        let words = [
            TranscriptSegmentDraft(startTime: 0, endTime: 1, text: "Olá", speakerID: nil, confidence: 1),
            TranscriptSegmentDraft(startTime: 2, endTime: 3, text: "Oi", speakerID: nil, confidence: 1)
        ]
        let aligned = SpeakerTurnAligner.assign(
            transcriptSegments: words,
            diarizationSegments: [
                .init(speakerID: first, startTime: 0, endTime: 1.5, confidence: 0.9),
                .init(speakerID: second, startTime: 1.5, endTime: 4, confidence: 0.9)
            ]
        )

        #expect(aligned.map(\.speakerID) == [first, second])
    }

    @Test func speechPreservesAttributedAudioRangesInsteadOfTimingTheEntirePhrase() {
        var first = AttributedString("Olá")
        first.audioTimeRange = CMTimeRange(start: CMTime(seconds: 1, preferredTimescale: 600),
            duration: CMTime(seconds: 0.5, preferredTimescale: 600))
        first.transcriptionConfidence = 0.9
        var second = AttributedString("Maria")
        second.audioTimeRange = CMTimeRange(start: CMTime(seconds: 3, preferredTimescale: 600),
            duration: CMTime(seconds: 1, preferredTimescale: 600))
        let result = SpeechTimedTextSegmentation.segments(from: first + AttributedString(" ") + second + AttributedString("."),
            fallbackRange: CMTimeRange(start: .zero, duration: CMTime(seconds: 8, preferredTimescale: 600)))
        #expect(result.map(\.text) == ["Olá", "Maria."])
        #expect(result.map(\.startTime) == [1, 3])
        #expect(result.map(\.endTime) == [1.5, 4])
        #expect(result[0].confidence == 0.9)
    }

    @Test func speechKeepsUntimedWordsWithoutInventingWordTimestamps() {
        let result = SpeechTimedTextSegmentation.segments(from: AttributedString("Palavras sem intervalos"),
            fallbackRange: CMTimeRange(start: CMTime(seconds: 10, preferredTimescale: 600),
                duration: CMTime(seconds: 6, preferredTimescale: 600)))
        #expect(result.count == 1)
        #expect(result[0].text == "Palavras sem intervalos")
        #expect(result[0].startTime == 10 && result[0].endTime == 16)
    }

    @Test func speechFallsBackForTheWholePhraseWhenAnUntimedWordWouldReorderText() {
        var first = AttributedString("Olá")
        first.audioTimeRange = CMTimeRange(start: CMTime(seconds: 1, preferredTimescale: 1_000),
            duration: CMTime(seconds: 1, preferredTimescale: 1_000))
        var last = AttributedString("tudo bem")
        last.audioTimeRange = CMTimeRange(start: CMTime(seconds: 4, preferredTimescale: 1_000),
            duration: CMTime(seconds: 1, preferredTimescale: 1_000))
        let parts = SpeechTimedTextSegmentation.segments(from: first + AttributedString(" Maria ") + last,
            fallbackRange: CMTimeRange(start: .zero, duration: CMTime(seconds: 8, preferredTimescale: 1_000)))
        #expect(parts.count == 1)
        #expect(parts[0].text == "Olá Maria tudo bem" && parts[0].startTime == 0 && parts[0].endTime == 8)
        let merged = TranscriptChunkMerger.merge([.init(text: parts[0].text, segments: parts.map {
            .init(startTime: $0.startTime, endTime: $0.endTime, text: $0.text, speakerID: nil, confidence: $0.confidence)
        })], audioDuration: 8)
        #expect(merged.text == "Olá Maria tudo bem")
    }

    @Test func speechRejectsNonIntersectingAndOutOfToleranceWordRangesWithoutLosingText() {
        let fallback = CMTimeRange(start: .zero, duration: CMTime(seconds: 1, preferredTimescale: 1_000))
        for bounds in [(1.001, 1.005), (-0.005, -0.001), (1.02, 1.04)] {
            var word = AttributedString("preservada")
            word.audioTimeRange = CMTimeRange(start: CMTime(seconds: bounds.0, preferredTimescale: 1_000),
                duration: CMTime(seconds: bounds.1 - bounds.0, preferredTimescale: 1_000))
            let parts = SpeechTimedTextSegmentation.segments(from: word, fallbackRange: fallback)
            #expect(parts.count == 1 && parts[0].text == "preservada")
            #expect(parts[0].startTime == 0 && parts[0].endTime == 1)
        }
    }

    @Test func speakerAlignmentAbstainsForMixedPhrasesOverlappingVoicesAndInsufficientCoverage() {
        let first = UUID(), second = UUID()
        let mixed = [
            DiarizationSegmentDraft(speakerID: first, startTime: 0, endTime: 6, confidence: 1),
            DiarizationSegmentDraft(speakerID: second, startTime: 6, endTime: 10, confidence: 1)
        ]
        #expect(SpeakerTurnAligner.speakerID(start: 0, end: 10, turns: mixed) == nil)
        #expect(SpeakerTurnAligner.speakerID(start: 0, end: 5, turns: mixed) == first)
        let simultaneous = [mixed[0], .init(speakerID: second, startTime: 1, endTime: 4, confidence: 1)]
        #expect(SpeakerTurnAligner.speakerID(start: 0, end: 5, turns: simultaneous) == nil)
        let repeated = Array(repeating: DiarizationSegmentDraft(speakerID: first, startTime: 0, endTime: 2, confidence: 1), count: 5)
        #expect(SpeakerTurnAligner.speakerID(start: 0, end: 5, turns: repeated) == nil)
        #expect(SpeakerTurnAligner.speakerID(start: .nan, end: 5, turns: repeated) == nil)
    }

    @Test func diarizationPreservesSimultaneousTurnsWithoutReplacingTheShorterVoice() {
        let first = UUID(), second = UUID()
        let turns = DiarizationPostProcessor.smoothAndMerge([
            .init(speakerID: first, startTime: 0, endTime: 4, confidence: 1),
            .init(speakerID: second, startTime: 1, endTime: 1.3, confidence: 1),
            .init(speakerID: first, startTime: 1.3, endTime: 5, confidence: 1)
        ])
        #expect(turns.contains { $0.speakerID == second && $0.startTime == 1 && $0.endTime == 1.3 })
        #expect(SpeakerTurnAligner.speakerID(start: 1, end: 1.3, turns: turns) == nil)
    }

    @Test func windowLinkingNeverCollapsesTwoLocalClustersOrFallsBackToASecondChoice() {
        let existing = UUID(), alternative = UUID()
        let local: [String: [Float]] = ["A": [1, 0], "B": [0.99, 0.01]]
        #expect(FluidAudioDiarizationProvider.linkProfiles(local, cleanDurations: ["A": 30, "B": 10], previousProfiles: [:]).isEmpty)
        let linked = FluidAudioDiarizationProvider.linkProfiles(local, cleanDurations: ["A": 30, "B": 10],
            previousProfiles: [existing.uuidString: [1, 0], alternative.uuidString: [0.6, 0.8]])
        #expect(linked.isEmpty, "Vozes quase empatadas não herdam arbitrariamente o perfil antigo")
        #expect(FluidAudioDiarizationProvider.linkProfiles(["A": [1, 0]], cleanDurations: ["A": 0.4],
            previousProfiles: [existing.uuidString: [1, 0]]).isEmpty)
    }

    @Test func speakerProfilesUseDurationWeightAndExcludeOverlappingSpeechFromEvidence() {
        let weighted = FluidAudioDiarizationProvider.weightedProfile([1, 0], weight: 100, adding: [0, 1], weight: 1)
        #expect(weighted.count == 2 && weighted[0] > 0.99 && weighted[1] < 0.02)
        #expect(SpeakerTurnAligner.uncoveredDuration(start: 0, end: 10, excluding: [(2, 5), (3, 7)]) == 5)
        #expect(FluidAudioDiarizationProvider.normalized([.nan, 1]).isEmpty)
    }

    @Test func diarizationCheckpointRoundTripsForResume() throws {
        let draft = DiarizationDraft(
            segments: [
                .init(
                    speakerID: UUID(),
                    startTime: 0,
                    endTime: 12,
                    confidence: 0.8
                )
            ]
        )

        let data = try JSONEncoder().encode(draft)
        #expect(try JSONDecoder().decode(DiarizationDraft.self, from: data) == draft)
    }

    @Test func diarizationWindowCheckpointPreservesStableSpeakerProfiles() throws {
        let audio = descriptor(duration: 3 * 60 * 60)
        let speakerID = DiarizationSpeakerIdentity.stableID(audio: audio, index: 0)
        var checkpoint = DiarizationCheckpoint(
            audioDuration: audio.duration,
            expectedSpeakerCount: 3
        )
        checkpoint.speakerProfiles[speakerID.uuidString] = [0.1, 0.2, 0.3]
        checkpoint.nextSpeakerIndex = 1
        checkpoint.windows = [
            .init(
                index: 0,
                segments: [
                    .init(
                        speakerID: speakerID,
                        startTime: 0,
                        endTime: 600,
                        confidence: 0.9
                    )
                ]
            )
        ]

        let data = try JSONEncoder().encode(checkpoint)
        let restored = try JSONDecoder().decode(
            DiarizationCheckpoint.self,
            from: data
        )
        #expect(restored == checkpoint)
        #expect(
            DiarizationSpeakerIdentity.stableID(audio: audio, index: 0)
                == speakerID
        )
    }

    @Test func legacyDiarizationCheckpointDoesNotSkipAnIncompleteWindow() throws {
        let legacyData = Data("""
        {
          "version": 1,
          "audioDuration": 600,
          "expectedSpeakerCount": null,
          "windows": [{ "index": 0, "segments": [] }],
          "speakerProfiles": {},
          "nextSpeakerIndex": 0
        }
        """.utf8)
        let legacy = try JSONDecoder().decode(DiarizationCheckpoint.self, from: legacyData)

        #expect(!legacy.isCompatible(audioDuration: 600, expectedSpeakerCount: nil))
        #expect(DiarizationCheckpoint.currentVersion == 7)
        let automatic = DiarizationSpeakerConstraintPolicy.configuration(expectedSpeakerCount: nil)
        #expect(automatic.clustering.constrainedAssignment)
        #expect(automatic.clustering.numSpeakers == nil)
        #expect(automatic.clustering.minSpeakers == nil && automatic.clustering.maxSpeakers == nil)
    }

    @Test func diarizationProgressIsMonotonicAndThrottled() {
        #expect(DiarizationProgressPolicy.next(
            last: 0.5,
            candidate: 0.4,
            force: false
        ) == nil)
        #expect(DiarizationProgressPolicy.next(
            last: 0.5,
            candidate: 0.505,
            force: false
        ) == nil)
        #expect(DiarizationProgressPolicy.next(
            last: 0.5,
            candidate: 0.6,
            force: false
        ) == 0.6)
    }

    @Test func recognitionOffsetsTimestampsAndDropsOverlapEvidence() async throws {
        let recognizer = FakeChunkRecognizer(outcomes: [
            0: [.success(chunk(text: "primeiro", start: 10, end: 11))],
            1: [
                .success(
                    RecognizedAudioChunk(
                        text: "repetido segundo",
                        segments: [
                            .init(startTime: 1, endTime: 1.4, text: "repetido", speakerID: nil, confidence: 1),
                            .init(startTime: 3, endTime: 4, text: "segundo", speakerID: nil, confidence: 1)
                        ]
                    )
                )
            ]
        ])
        let engine = makeEngine(recognizer: recognizer)
        let checkpoint = CheckpointBox()

        let output = try await engine.transcribe(
            audio: descriptor(duration: 120),
            locale: Locale(identifier: "pt-BR"),
            checkpoint: nil,
            progress: { _, _ in },
            checkpointUpdated: { await checkpoint.store($0) }
        )

        #expect(output.segments.map(\.text) == ["primeiro", "segundo"])
        #expect(output.segments.map(\.startTime) == [10, 61])
    }

    @Test func interruptedChunkRetriesWithBackoff() async throws {
        let recognizer = FakeChunkRecognizer(outcomes: [
            0: [
                .failure(domain: "kAFAssistantErrorDomain", code: 1107),
                .success(chunk(text: "recuperado", start: 1, end: 2))
            ]
        ])
        let scheduler = FakeRetryScheduler()
        let engine = makeEngine(recognizer: recognizer, scheduler: scheduler)
        let checkpoint = CheckpointBox()

        let output = try await engine.transcribe(
            audio: descriptor(duration: 30),
            locale: Locale(identifier: "pt-BR"),
            checkpoint: nil,
            progress: { _, _ in },
            checkpointUpdated: { await checkpoint.store($0) }
        )

        let calls = await recognizer.recordedCalls()
        let sleepCount = await scheduler.recordedSleepCount()
        #expect(output.text == "recuperado")
        #expect(calls == [0, 0])
        #expect(sleepCount == 1)
        let savedCheckpoint = await checkpoint.snapshot()
        let checkpointUpdates = await checkpoint.updateCount
        #expect(savedCheckpoint?.chunks[0].attempts == 2)
        #expect(checkpointUpdates == 1)
    }

    @Test func resumeSkipsTheChunkAlreadyPersisted() async throws {
        let firstRecognizer = FakeChunkRecognizer(outcomes: [
            0: [.success(chunk(text: "já salvo", start: 1, end: 2))],
            1: [.cancelled]
        ])
        let checkpoint = CheckpointBox()
        let firstEngine = makeEngine(
            recognizer: firstRecognizer,
            retryPolicy: .init(maxAttempts: 1, initialDelay: 0)
        )

        await #expect(throws: CancellationError.self) {
            try await firstEngine.transcribe(
                audio: descriptor(duration: 120),
                locale: Locale(identifier: "pt-BR"),
                checkpoint: nil,
                progress: { _, _ in },
                checkpointUpdated: { await checkpoint.store($0) }
            )
        }
        let checkpointSnapshot = await checkpoint.snapshot()
        let saved = try #require(checkpointSnapshot)
        #expect(saved.chunks[0].isCompleted)
        #expect(!saved.chunks[1].isCompleted)
        let persisted = try JSONEncoder().encode(saved)
        let restored = try JSONDecoder().decode(TranscriptionCheckpoint.self, from: persisted)

        let resumedRecognizer = FakeChunkRecognizer(outcomes: [
            1: [.success(chunk(text: "continuação", start: 3, end: 4))]
        ])
        let resumedEngine = makeEngine(recognizer: resumedRecognizer)
        let output = try await resumedEngine.transcribe(
            audio: descriptor(duration: 120),
            locale: Locale(identifier: "pt-BR"),
            checkpoint: restored,
            progress: { _, _ in },
            checkpointUpdated: { await checkpoint.store($0) }
        )

        let resumedCalls = await resumedRecognizer.recordedCalls()
        #expect(resumedCalls == [1])
        #expect(output.text == "já salvo continuação")
    }

    @Test func noSpeechErrorCompletesTheChunkAsEmpty() async throws {
        let recognizer = FakeChunkRecognizer(outcomes: [
            0: [.failure(domain: "kAFAssistantErrorDomain", code: 1110)]
        ])
        let checkpoint = CheckpointBox()

        let output = try await makeEngine(recognizer: recognizer).transcribe(
            audio: descriptor(duration: 30),
            locale: Locale(identifier: "pt-BR"),
            checkpoint: nil,
            progress: { _, _ in },
            checkpointUpdated: { await checkpoint.store($0) }
        )

        #expect(output.text.isEmpty)
        let savedCheckpoint = await checkpoint.snapshot()
        let checkpointUpdates = await checkpoint.updateCount
        #expect(savedCheckpoint?.chunks[0].isCompleted == true)
        #expect(checkpointUpdates == 1)
        let calls = await recognizer.recordedCalls()
        #expect(calls == [0])
    }

    @Test func energyGateSkipsSilentAudioWithoutCallingRecognizer() async throws {
        let recognizer = FakeChunkRecognizer(outcomes: [:])
        let energyMeter = FakeEnergyMeter(isSilent: true)
        let checkpoint = CheckpointBox()

        let output = try await makeEngine(
            recognizer: recognizer,
            energyMeter: energyMeter
        ).transcribe(
            audio: descriptor(duration: 30),
            locale: Locale(identifier: "pt-BR"),
            checkpoint: nil,
            progress: { _, _ in },
            checkpointUpdated: { await checkpoint.store($0) }
        )

        #expect(output.text.isEmpty)
        let calls = await recognizer.recordedCalls()
        let measurements = await energyMeter.recordedMeasurementCount()
        #expect(calls.isEmpty)
        #expect(measurements == 1)
        let checkpointUpdates = await checkpoint.updateCount
        #expect(checkpointUpdates == 1)
    }

    @Test func retryableFailureStopsAtTheGlobalAttemptCapWithoutCompletingTheChunk() async throws {
        let failures = Array(
            repeating: FakeRecognitionOutcome.failure(
                domain: "kAFAssistantErrorDomain",
                code: 1107
            ),
            count: 4
        )
        let recognizer = FakeChunkRecognizer(outcomes: [0: failures])
        let scheduler = FakeRetryScheduler()
        let engine = makeEngine(
            recognizer: recognizer,
            scheduler: scheduler,
            retryPolicy: .init(maxAttempts: 4, initialDelay: 0)
        )
        let checkpoint = CheckpointBox()

        await #expect(throws: TranscriptionError.self) {
            try await engine.transcribe(
                audio: descriptor(duration: 30),
                locale: Locale(identifier: "pt-BR"),
                checkpoint: nil,
                progress: { _, _ in },
                checkpointUpdated: { await checkpoint.store($0) }
            )
        }

        let callCount = await recognizer.recordedCalls().count
        let sleepCount = await scheduler.recordedSleepCount()
        let saved = await checkpoint.snapshot()
        #expect(callCount == 4)
        #expect(sleepCount == 3)
        #expect(saved?.chunks[0].attempts == 4)
        #expect(saved?.chunks[0].isCompleted == false)
        #expect(saved?.chunks[0].lastErrorRetryable == true)
    }

    @Test func retryCapContinuesFromPersistedAttemptCount() async throws {
        let descriptor = descriptor(duration: 30)
        let plans = TranscriptionChunkingPolicy.default.chunks(
            for: descriptor.duration
        )
        var persisted = TranscriptionCheckpoint(
            audioDuration: descriptor.duration,
            localeIdentifier: "pt-BR",
            chunks: plans
        )
        persisted.chunks[0].attempts = 3
        let recognizer = FakeChunkRecognizer(outcomes: [
            0: [.failure(domain: "kAFAssistantErrorDomain", code: 1107)]
        ])
        let checkpoint = CheckpointBox()

        await #expect(throws: TranscriptionError.self) {
            try await makeEngine(recognizer: recognizer).transcribe(
                audio: descriptor,
                locale: Locale(identifier: "pt-BR"),
                checkpoint: persisted,
                progress: { _, _ in },
                checkpointUpdated: { await checkpoint.store($0) }
            )
        }

        let calls = await recognizer.recordedCalls()
        let saved = await checkpoint.snapshot()
        #expect(calls == [0])
        #expect(saved?.chunks[0].attempts == 4)
        #expect(saved?.chunks[0].isCompleted == false)
    }

    @Test func failedChunkPreventsCompletionButLaterChunksAreStillPreserved() async throws {
        let failures = Array(
            repeating: FakeRecognitionOutcome.failure(
                domain: "kAFAssistantErrorDomain",
                code: 1107
            ),
            count: 4
        )
        let recognizer = FakeChunkRecognizer(outcomes: [
            0: failures,
            1: [.success(chunk(text: "continuação preservada", start: 3, end: 4))]
        ])
        let checkpoint = CheckpointBox()

        await #expect(throws: TranscriptionError.self) {
            try await makeEngine(
                recognizer: recognizer,
                retryPolicy: .init(maxAttempts: 4, initialDelay: 0)
            ).transcribe(
                audio: descriptor(duration: 90),
                locale: Locale(identifier: "pt-BR"),
                checkpoint: nil,
                progress: { _, _ in },
                checkpointUpdated: { await checkpoint.store($0) }
            )
        }

        let saved = await checkpoint.snapshot()
        #expect(saved?.chunks[0].lastErrorMessage != nil)
        #expect(saved?.chunks[0].isCompleted == false)
        #expect(saved?.chunks[1].result?.text == "continuação preservada")
    }

    @Test func manualRetryResetsOnlyIncompleteChunks() {
        let plans = TranscriptionChunkingPolicy.default.chunks(for: 120)
        var checkpoint = TranscriptionCheckpoint(
            audioDuration: 120,
            localeIdentifier: "pt-BR",
            chunks: plans
        )
        checkpoint.chunks[0].result = RecognizedAudioChunkCheckpoint(
            text: "já salvo",
            segments: []
        )
        checkpoint.chunks[1].attempts = 4
        checkpoint.chunks[1].lastErrorMessage = "Serviço interrompido"
        checkpoint.chunks[1].lastFailureDiagnostic = .speechServiceInterrupted
        checkpoint.chunks[1].lastErrorRetryable = true

        let didReset = checkpoint.resetIncompleteChunksForManualRetry()
        #expect(didReset)
        #expect(checkpoint.chunks[0].result?.text == "já salvo")
        #expect(checkpoint.chunks[1].result == nil)
        #expect(checkpoint.chunks[1].attempts == 0)
        #expect(checkpoint.chunks[1].lastErrorMessage == nil)
        #expect(checkpoint.chunks[1].lastFailureDiagnostic == nil)
        #expect(checkpoint.chunks[1].lastErrorRetryable == nil)
    }

    @Test func partialRecognitionAdvancesElapsedAudioProgress() async throws {
        let recognizer = FakeChunkRecognizer(
            outcomes: [0: [.success(chunk(text: "fala", start: 1, end: 12))]],
            progressByChunk: [0: 12]
        )
        let progress = ProgressBox()
        let live = LiveResultBox()

        _ = try await makeEngine(recognizer: recognizer).transcribe(
            audio: descriptor(duration: 30),
            locale: Locale(identifier: "pt-BR"),
            checkpoint: nil,
            progress: { value, label in
                await progress.store(value: value, label: label)
            },
            checkpointUpdated: { _ in },
            liveResult: { await live.store($0) }
        )

        let progressValues = await progress.values
        let progressLabels = await progress.labels
        let liveTexts = await live.texts
        #expect(progressValues.contains { $0 >= 0.4 })
        #expect(progressLabels.contains { $0.contains("00:12 de 00:30") })
        #expect(liveTexts.contains("fala"))
    }

    @Test func expirationCancellationKeepsIncompleteChunkOutOfCheckpoint() async {
        let recognizer = FakeChunkRecognizer(outcomes: [0: [.cancelled]])
        let checkpoint = CheckpointBox()

        await #expect(throws: CancellationError.self) {
            try await makeEngine(recognizer: recognizer).transcribe(
                audio: descriptor(duration: 30),
                locale: Locale(identifier: "pt-BR"),
                checkpoint: nil,
                progress: { _, _ in },
                checkpointUpdated: { await checkpoint.store($0) }
            )
        }

        let checkpointUpdates = await checkpoint.updateCount
        #expect(checkpointUpdates == 0)
    }

    @Test func assistantConnectionErrorMapsToFriendlyPortuguese() {
        let raw = NSError(domain: "kAFAssistantErrorDomain", code: 1107)
        let message = TranscriptionErrorMapper.userMessage(for: raw)

        #expect(message.contains("interrompido"))
        #expect(!message.contains("kAFAssistantErrorDomain"))
        #expect(!message.contains("1107"))
    }

    @Test func failureDiagnosticsAreStableAndContainNoRawAppleError() {
        let interrupted = NSError(domain: "kAFAssistantErrorDomain", code: 1107)
        let unexpected = NSError(domain: "kAFAssistantErrorDomain", code: 9999)

        #expect(TranscriptionErrorMapper.diagnostic(for: interrupted) == .speechServiceInterrupted)
        #expect(TranscriptionErrorMapper.diagnostic(for: unexpected) == .unexpectedAppleSpeechFailure)
    }

    @Test func missingDiarizationModelsRequestWiFiAndRemainRetryable() {
        let error = TranscriptionError.diarizationModelsUnavailable
        #expect(error.localizedDescription.localizedCaseInsensitiveContains("Wi‑Fi"))
        #expect(error.isRetryable)
    }

    @Test func silencePolicyUsesRMSAndKeepsQuietSpeechAboveTheThreshold() {
        #expect(AudioSilencePolicy.isSilent(sumOfSquares: 0, sampleCount: 48_000))
        #expect(!AudioSilencePolicy.isSilent(sumOfSquares: 4, sampleCount: 48_000))
    }

    @Test func retryBackoffIsExponential() {
        let policy = TranscriptionRetryPolicy(maxAttempts: 4, initialDelay: 1)
        #expect(policy.delay(beforeRetry: 1) == .seconds(1))
        #expect(policy.delay(beforeRetry: 2) == .seconds(2))
        #expect(policy.delay(beforeRetry: 3) == .seconds(4))
    }

    @Test func failedJobsResumeOnlyWhenRetryableOrFromAnOlderPipeline() {
        #expect(ProcessingJobResumePolicy.shouldAutomaticallyResume(
            state: .failed,
            errorIsRetryable: true,
            pipelineVersion: TranscriptionPipelineVersion.current,
            automaticResumeAttempts: 0
        ))
        #expect(ProcessingJobResumePolicy.shouldAutomaticallyResume(
            state: .failed,
            errorIsRetryable: false,
            pipelineVersion: "2",
            automaticResumeAttempts: 0
        ))
        #expect(!ProcessingJobResumePolicy.shouldAutomaticallyResume(
            state: .failed,
            errorIsRetryable: true,
            pipelineVersion: TranscriptionPipelineVersion.current,
            automaticResumeAttempts: ProcessingJobResumePolicy.maximumAutomaticResumes
        ))
    }

    @Test @MainActor func savingANewRecordingCreatesExactlyOneQueuedJob() throws {
        let container = try makeModelContainer()
        let context = ModelContext(container)
        let recording = Recording(
            title: "Nova reunião",
            duration: 120,
            originalAudioPath: "OriginalAudio/new.m4a"
        )
        context.insert(recording)
        let coordinator = ProcessingCoordinator()
        let initialRevision = coordinator.pendingWorkRevision

        coordinator.enqueueAfterRecordingIsSaved(
            recording: recording,
            in: context,
            profile: .balanced,
            preference: .iPhoneFirst
        )
        coordinator.enqueueAfterRecordingIsSaved(
            recording: recording,
            in: context,
            profile: .balanced,
            preference: .iPhoneFirst
        )

        #expect(recording.processingJobs.count == 1)
        #expect(recording.processingJobs[0].state == .queued)
        #expect(coordinator.pendingWorkRevision == initialRevision + 1)
    }

    @Test @MainActor func savingARecordingImmediatelyAppliesItsProcessingPolicy() async throws {
        let container = try makeModelContainer()
        let context = ModelContext(container)
        let recording = Recording(
            title: "Reunião com agenda manual",
            duration: 120,
            originalAudioPath: "OriginalAudio/manual.m4a"
        )
        context.insert(recording)
        let coordinator = ProcessingCoordinator()

        await coordinator.startAfterRecordingIsSaved(
            recording: recording,
            in: context,
            profile: .balanced,
            preference: .iPhoneFirst,
            policy: ProcessingPolicyConfiguration(
                schedule: .manual,
                deferBelowTwentyPercent: true
            ),
            resources: ProcessingResourceSnapshot(
                batteryLevel: 0.8,
                isOnExternalPower: false,
                isOnWiFi: true,
                lowPowerModeEnabled: false,
                thermalState: .nominal
            ),
            locale: Locale(identifier: "pt-BR")
        )

        #expect(recording.processingJobs.count == 1)
        #expect(recording.processingJobs[0].state == .waitingForManual)
        #expect(recording.processingJobs[0].deferralReason == .manualSchedule)
    }

    @Test @MainActor func appWorkerGateAllowsOnlyOneTranscriptionLoop() {
        let gate = TranscriptionWorkerGate()
        #expect(gate.acquire())
        #expect(!gate.acquire())
        gate.release()
        #expect(gate.acquire())
    }

    @Test func backgroundPoliciesUsePermittedIdentifiersAndScheduleRequirements() {
        let id = BackgroundTranscriptionPolicy.continuedIdentifier(
            recordingID: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        )
        #expect(id.hasPrefix(BackgroundTranscriptionPolicy.continuedPrefix))
        #expect(id != BackgroundTranscriptionPolicy.continuedWildcard)
        #expect(BackgroundTranscriptionPolicy.continuedWildcard.hasSuffix(".*"))
        #expect(
            BackgroundTranscriptionPolicy.continuedWildcard
                == "com.miguelbastos.prometheus.transcription.continued.*"
        )
        #expect(
            BackgroundTranscriptionPolicy.automaticRequirements(for: .automatic)
                .requiresExternalPower == false
        )
        #expect(
            BackgroundTranscriptionPolicy.automaticRequirements(for: .whenCharging)
                .requiresExternalPower
        )
    }

    @Test func launchCleanupRemovesOrphanedTranscriptionFiles() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        try Data("orphan".utf8).write(
            to: directory.appendingPathComponent("chunk.caf")
        )

        TranscriptionTemporaryFileCleanup.cleanup(directories: [directory])

        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }

    @Test func speechAnalyzerFeatureFlagIsOffByDefaultStrategy() {
        #expect(SpeechProviderStrategy.selected(useSpeechAnalyzer: false) == .speechRecognizer)
        #expect(SpeechProviderStrategy.selected(useSpeechAnalyzer: true) == .speechAnalyzerWithFallback)
    }

    @Test func engineMetadataNamesTheProviderThatProducedTheTranscript() {
        let analyzer = SpeechRecognitionProviderDescriptor(
            name: "SpeechAnalyzer on-device",
            version: "SpeechAnalyzer test"
        )
        let summary = SpeechProviderMetadata.summary(
            providers: [analyzer],
            osVersion: "iOS test"
        )

        #expect(summary == analyzer)
    }

    @Test func analyzerFailureFallsBackToSpeechRecognizerAndReportsActualProvider() async throws {
        let primary = FakeChunkRecognizer(outcomes: [
            0: [.failure(domain: "SpeechAnalyzerTest", code: 1)]
        ])
        let expectedProvider = SpeechRecognitionProviderDescriptor(
            name: "SFSpeechRecognizer on-device",
            version: "test"
        )
        let fallback = FakeChunkRecognizer(outcomes: [
            0: [
                .success(
                    RecognizedAudioChunk(
                        text: "fallback",
                        segments: [],
                        provider: expectedProvider
                    )
                )
            ]
        ])
        let recognizer = FallbackSpeechChunkRecognizer(primary: primary, fallback: fallback)

        let result = try await recognizer.recognize(
            audioURL: URL(fileURLWithPath: "/tmp/0.caf"),
            locale: Locale(identifier: "pt-BR"),
            timeout: 30,
            progress: { _, _ in }
        )

        #expect(result.provider == expectedProvider)
        let fallbackCalls = await fallback.recordedCalls()
        #expect(fallbackCalls == [0])
    }

    @Test func automaticLocaleUsesDeviceLanguageAndFallsBackToPortuguese() {
        let supported = [Locale(identifier: "pt-BR"), Locale(identifier: "en-US")]
        #expect(
            SpeechLocalePolicy.preferredAutomaticLocale(
                deviceLocale: Locale(identifier: "en-GB"),
                supportedLocales: supported
            ).identifier(.bcp47) == "en-US"
        )
        #expect(
            SpeechLocalePolicy.preferredAutomaticLocale(
                deviceLocale: Locale(identifier: "zz-ZZ"),
                supportedLocales: supported
            ).identifier(.bcp47) == "pt-BR"
        )
    }

    private func makeEngine(
        recognizer: FakeChunkRecognizer,
        energyMeter: FakeEnergyMeter = FakeEnergyMeter(isSilent: false),
        scheduler: FakeRetryScheduler = FakeRetryScheduler(),
        retryPolicy: TranscriptionRetryPolicy = .default
    ) -> ChunkedTranscriptionEngine {
        ChunkedTranscriptionEngine(
            recognizer: recognizer,
            materializer: FakeChunkMaterializer(),
            energyMeter: energyMeter,
            scheduler: scheduler,
            retryPolicy: retryPolicy
        )
    }

    nonisolated private func descriptor(duration: TimeInterval) -> AudioAssetDescriptor {
        AudioAssetDescriptor(url: URL(fileURLWithPath: "/tmp/fake-audio.m4a"), duration: duration, format: "m4a")
    }

    nonisolated private func chunk(text: String, start: TimeInterval, end: TimeInterval) -> RecognizedAudioChunk {
        RecognizedAudioChunk(
            text: text,
            segments: [
                .init(startTime: start, endTime: end, text: text, speakerID: nil, confidence: 1)
            ]
        )
    }

    @MainActor
    private func makeModelContainer() throws -> ModelContainer {
        try ModelContainer(
            for: Recording.self,
            AudioAsset.self,
            Transcript.self,
            TranscriptSegment.self,
            Speaker.self,
            MeetingAnalysis.self,
            AnalysisItem.self,
            ProcessingJob.self,
            ProcessingResult.self,
            configurations: ModelConfiguration(
                isStoredInMemoryOnly: true,
                cloudKitDatabase: .none
            )
        )
    }
}

private enum FakeRecognitionOutcome: Sendable {
    case success(RecognizedAudioChunk)
    case failure(domain: String, code: Int)
    case cancelled
}

nonisolated private struct FakeChunkRecognizer: SpeechChunkRecognizing {
    private let initialOutcomes: [Int: [FakeRecognitionOutcome]]
    private let progressByChunk: [Int: TimeInterval]
    private let state = FakeChunkRecognizerState()

    init(
        outcomes: [Int: [FakeRecognitionOutcome]],
        progressByChunk: [Int: TimeInterval] = [:]
    ) {
        self.initialOutcomes = outcomes
        self.progressByChunk = progressByChunk
    }

    func recognize(
        audioURL: URL,
        locale: Locale,
        timeout: TimeInterval,
        progress: @escaping @Sendable (TimeInterval, RecognizedAudioChunk?) async -> Void
    ) async throws -> RecognizedAudioChunk {
        let index = Int(audioURL.deletingPathExtension().lastPathComponent) ?? -1
        guard let outcome = await state.take(
            index: index,
            initialOutcomes: initialOutcomes
        ) else {
            throw NSError(domain: "FakeMissingOutcome", code: index)
        }
        if let elapsed = progressByChunk[index] {
            let partial: RecognizedAudioChunk?
            if case .success(let result) = outcome {
                partial = result
            } else {
                partial = nil
            }
            await progress(elapsed, partial)
        }
        switch outcome {
        case .success(let result):
            return result
        case let .failure(domain, code):
            throw NSError(domain: domain, code: code)
        case .cancelled:
            throw CancellationError()
        }
    }

    func recordedCalls() async -> [Int] {
        await state.calls
    }
}

private actor FakeChunkRecognizerState {
    private var outcomes: [Int: [FakeRecognitionOutcome]]?
    private(set) var calls: [Int] = []

    func take(
        index: Int,
        initialOutcomes: [Int: [FakeRecognitionOutcome]]
    ) -> FakeRecognitionOutcome? {
        if outcomes == nil {
            outcomes = initialOutcomes
        }
        calls.append(index)
        guard var queue = outcomes?[index], !queue.isEmpty else { return nil }
        let outcome = queue.removeFirst()
        outcomes?[index] = queue
        return outcome
    }
}

nonisolated private struct FakeChunkMaterializer: AudioChunkMaterializing {
    func materialize(audio: AudioAssetDescriptor, chunk: TranscriptionChunk) async throws -> MaterializedAudioChunk {
        MaterializedAudioChunk(
            url: URL(fileURLWithPath: "/tmp/\(chunk.index).caf"),
            shouldRemoveAfterUse: false
        )
    }

    func remove(_ chunk: MaterializedAudioChunk) async {}
}

nonisolated private struct FakeEnergyMeter: AudioEnergyMeasuring {
    let isSilent: Bool
    private let state = FakeEnergyMeterState()

    init(isSilent: Bool) {
        self.isSilent = isSilent
    }

    func isSilent(audioURL: URL) async throws -> Bool {
        await state.recordMeasurement()
        return isSilent
    }

    func recordedMeasurementCount() async -> Int {
        await state.measurementCount
    }
}

private actor FakeEnergyMeterState {
    private(set) var measurementCount = 0

    func recordMeasurement() {
        measurementCount += 1
    }
}

nonisolated private struct FakeRetryScheduler: TranscriptionRetryScheduling {
    private let recorder: RetrySleepRecorder

    init(recorder: RetrySleepRecorder = RetrySleepRecorder()) {
        self.recorder = recorder
    }

    func sleep(for delay: Duration) async throws {
        await recorder.recordSleep()
    }

    func recordedSleepCount() async -> Int {
        await recorder.sleepCount
    }
}

private actor RetrySleepRecorder {
    private(set) var sleepCount = 0

    func recordSleep() {
        sleepCount += 1
    }
}

private actor CheckpointBox {
    private var value: TranscriptionCheckpoint?
    private(set) var updateCount = 0

    func store(_ checkpoint: TranscriptionCheckpoint) {
        value = checkpoint
        updateCount += 1
    }

    func snapshot() -> TranscriptionCheckpoint? {
        value
    }
}

private actor ProgressBox {
    private(set) var values: [Double] = []
    private(set) var labels: [String] = []

    func store(value: Double, label: String) {
        values.append(value)
        labels.append(label)
    }
}

private actor LiveResultBox {
    private(set) var texts: [String] = []

    func store(_ result: RecognizedAudioChunk) {
        texts.append(result.text)
    }
}
