import AVFoundation
import CryptoKit
import Foundation

actor PlannedSpeechRecognizer: MacSpeechRecognizing {
    enum Mode: Sendable { case normal, failSecond, cancelSecond, empty }
    let mode: Mode
    private var count = 0
    init(_ mode: Mode = .normal) { self.mode = mode }
    func calls() -> Int { count }
    func prepare(locale: String) {}
    func recognize(url: URL, locale: String) throws -> [CloudTranscriptSegment] {
        count += 1
        if mode == .failSecond, count == 2 { throw URLError(.cannotDecodeContentData) }
        if mode == .cancelSecond, count == 2 { throw CancellationError() }
        if mode == .empty { return [] }
        let file = try AVAudioFile(forReading: url)
        precondition(file.length > 0)
        return [CloudTranscriptSegment(id: UUID(), startTime: 1, endTime: 2,
            text: "Trecho de teste \(count)", speakerID: nil, confidence: nil)]
    }
}

@main
struct MacTranscriptionChecks {
    static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("prometheus-stt-checks-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("original.caf")
        try makeAudio(at: source)
        let originalHash = SHA256.hash(data: try Data(contentsOf: source))
        let envelope = fixture(url: source)
        let cacheRoot = root.appendingPathComponent("checkpoints")
        let store = MacTranscriptionStore(root: cacheRoot)
        let failed = PlannedSpeechRecognizer(.failSecond)
        do {
            _ = try await MacTranscriptionEngine(recognizer: failed, store: store)
                .transcribe(envelope: envelope, url: source, progress: { _, _, _ in })
            preconditionFailure("Falha simulada não interrompeu o pipeline")
        } catch let error as URLError { precondition(error.code == .cannotDecodeContentData) }
        let partial = try await MacTranscriptionStore(root: cacheRoot).load(for: envelope)
        precondition(partial?.chunks.count == 1 && partial?.isComplete == false)
        let completedID = partial?.transcriptID

        let resumed = PlannedSpeechRecognizer()
        let complete = try await MacTranscriptionEngine(recognizer: resumed, store: store)
            .transcribe(envelope: envelope, url: source, progress: { _, _, _ in })
        let resumedCalls = await resumed.calls()
        precondition(resumedCalls == 2)
        precondition(complete.isComplete && complete.chunks.count == 3)
        precondition(complete.transcriptID == completedID)
        precondition(complete.transcript.segments.map(\.startTime) == [1, 61, 121])
        precondition(complete.transcript.segments.allSatisfy { $0.speakerID == nil })
        let disk = try await MacTranscriptionStore(root: cacheRoot).load(for: envelope)
        precondition(disk == complete)

        let reused = PlannedSpeechRecognizer()
        _ = try await MacTranscriptionEngine(recognizer: reused, store: store)
            .transcribe(envelope: envelope, url: source, progress: { _, _, _ in })
        let reusedCalls = await reused.calls()
        precondition(reusedCalls == 0)

        let canceledStore = MacTranscriptionStore(root: root.appendingPathComponent("canceled"))
        do {
            _ = try await MacTranscriptionEngine(recognizer: PlannedSpeechRecognizer(.cancelSecond), store: canceledStore)
                .transcribe(envelope: envelope, url: source, progress: { _, _, _ in })
            preconditionFailure("Cancelamento simulado foi ignorado")
        } catch is CancellationError {}
        let canceled = try await canceledStore.load(for: envelope)
        precondition(canceled?.chunks.count == 1 && canceled?.isComplete == false)

        let silentStore = MacTranscriptionStore(root: root.appendingPathComponent("silent"))
        do {
            _ = try await MacTranscriptionEngine(recognizer: PlannedSpeechRecognizer(.empty), store: silentStore)
                .transcribe(envelope: envelope, url: source, progress: { _, _, _ in })
            preconditionFailure("Silêncio foi marcado como transcrição concluída")
        } catch MacTranscriptionError.noSpeech {}
        let retry = PlannedSpeechRecognizer()
        let retried = try await MacTranscriptionEngine(recognizer: retry, store: silentStore)
            .transcribe(envelope: envelope, url: source, progress: { _, _, _ in })
        let retriedCalls = await retry.calls()
        precondition(retried.isComplete && retriedCalls == 3)
        let finalHash = SHA256.hash(data: try Data(contentsOf: source))
        precondition(finalHash == originalHash)

        print("PASS: checkpoint de falha; retomada só dos trechos pendentes; timestamps globais; cancelamento; resultado reutilizado sem nova inferência; repetição após silêncio; áudio original íntegro.")
    }

    static func makeAudio(at url: URL) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8_000)!
        buffer.frameLength = 8_000
        for index in 0 ..< 8_000 { buffer.floatChannelData![0][index] = 0 }
        for _ in 0 ..< 260 { try file.write(from: buffer) }
    }

    static func fixture(url: URL) -> CloudRecordingEnvelope {
        let bytes = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        return CloudRecordingEnvelope(schemaVersion: 2, recordingID: UUID(), title: "Fixture",
            createdAt: .now, startedAt: nil, endedAt: nil, duration: 130, state: "saved", notes: "",
            languageIdentifier: "pt-BR", captureSessionID: nil,
            audio: CloudAudioDescriptor(format: "m4a", totalBytes: bytes, duration: 130, checksum: nil,
                artifacts: [CloudAudioArtifact(remoteName: "audio.m4a", checksum: nil, byteCount: bytes)]),
            transcript: nil, speakers: nil, analysis: nil)
    }
}
