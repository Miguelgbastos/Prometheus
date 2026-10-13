import Foundation
import Testing
@testable import Presenca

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

    @Test @MainActor func recognitionOffsetsTimestampsAndDropsOverlapEvidence() async throws {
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
            checkpointUpdated: { checkpoint.value = $0 }
        )

        #expect(output.segments.map(\.text) == ["primeiro", "segundo"])
        #expect(output.segments.map(\.startTime) == [10, 61])
    }

    @Test @MainActor func interruptedChunkRetriesWithBackoff() async throws {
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
            checkpointUpdated: { checkpoint.value = $0 }
        )

        let calls = await recognizer.calls
        let sleepCount = await scheduler.recordedSleepCount()
        #expect(output.text == "recuperado")
        #expect(calls == [0, 0])
        #expect(sleepCount == 1)
        #expect(checkpoint.value?.chunks[0].attempts == 2)
    }

    @Test @MainActor func resumeSkipsTheChunkAlreadyPersisted() async throws {
        let firstRecognizer = FakeChunkRecognizer(outcomes: [
            0: [.success(chunk(text: "já salvo", start: 1, end: 2))],
            1: [.failure(domain: "FakeFatal", code: 1)]
        ])
        let checkpoint = CheckpointBox()
        let firstEngine = makeEngine(
            recognizer: firstRecognizer,
            retryPolicy: .init(maxRetries: 0, initialDelay: 0)
        )

        await #expect(throws: TranscriptionError.self) {
            try await firstEngine.transcribe(
                audio: descriptor(duration: 120),
                locale: Locale(identifier: "pt-BR"),
                checkpoint: nil,
                progress: { _, _ in },
                checkpointUpdated: { checkpoint.value = $0 }
            )
        }
        let saved = try #require(checkpoint.value)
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
            checkpointUpdated: { checkpoint.value = $0 }
        )

        let resumedCalls = await resumedRecognizer.calls
        #expect(resumedCalls == [1])
        #expect(output.text == "já salvo continuação")
    }

    @Test @MainActor func noSpeechErrorCompletesTheChunkAsEmpty() async throws {
        let recognizer = FakeChunkRecognizer(outcomes: [
            0: [.failure(domain: "kAFAssistantErrorDomain", code: 1110)]
        ])
        let checkpoint = CheckpointBox()

        let output = try await makeEngine(recognizer: recognizer).transcribe(
            audio: descriptor(duration: 30),
            locale: Locale(identifier: "pt-BR"),
            checkpoint: nil,
            progress: { _, _ in },
            checkpointUpdated: { checkpoint.value = $0 }
        )

        #expect(output.text.isEmpty)
        #expect(checkpoint.value?.chunks[0].isCompleted == true)
    }

    @Test func assistantConnectionErrorMapsToFriendlyPortuguese() {
        let raw = NSError(domain: "kAFAssistantErrorDomain", code: 1107)
        let message = TranscriptionErrorMapper.userMessage(for: raw)

        #expect(message.contains("interrompido"))
        #expect(!message.contains("kAFAssistantErrorDomain"))
        #expect(!message.contains("1107"))
    }

    @MainActor
    private func makeEngine(
        recognizer: FakeChunkRecognizer,
        scheduler: FakeRetryScheduler = FakeRetryScheduler(),
        retryPolicy: TranscriptionRetryPolicy = .default
    ) -> ChunkedTranscriptionEngine {
        ChunkedTranscriptionEngine(
            recognizer: recognizer,
            materializer: FakeChunkMaterializer(),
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
}

private enum FakeRecognitionOutcome: Sendable {
    case success(RecognizedAudioChunk)
    case failure(domain: String, code: Int)
}

private actor FakeChunkRecognizer: SpeechChunkRecognizing {
    private var outcomes: [Int: [FakeRecognitionOutcome]]
    private(set) var calls: [Int] = []

    init(outcomes: [Int: [FakeRecognitionOutcome]]) {
        self.outcomes = outcomes
    }

    func recognize(audioURL: URL, locale: Locale, timeout: TimeInterval) async throws -> RecognizedAudioChunk {
        let index = Int(audioURL.deletingPathExtension().lastPathComponent) ?? -1
        calls.append(index)
        guard var queue = outcomes[index], !queue.isEmpty else {
            throw NSError(domain: "FakeMissingOutcome", code: index)
        }
        let outcome = queue.removeFirst()
        outcomes[index] = queue
        switch outcome {
        case .success(let result):
            return result
        case let .failure(domain, code):
            throw NSError(domain: domain, code: code)
        }
    }
}

private actor FakeChunkMaterializer: AudioChunkMaterializing {
    func materialize(audio: AudioAssetDescriptor, chunk: TranscriptionChunk) async throws -> MaterializedAudioChunk {
        MaterializedAudioChunk(
            url: URL(fileURLWithPath: "/tmp/\(chunk.index).caf"),
            shouldRemoveAfterUse: false
        )
    }

    func remove(_ chunk: MaterializedAudioChunk) async {}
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

@MainActor
private final class CheckpointBox {
    var value: TranscriptionCheckpoint?
}
