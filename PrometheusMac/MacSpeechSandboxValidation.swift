#if DEBUG
import AVFoundation
import Foundation

/// Exercita o SpeechAnalyzer no sandbox e na assinatura reais usando apenas a
/// fixture sintética explicitamente preparada em Prometheus/Validation.
enum MacSpeechSandboxValidation {
    static func run() async {
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return }
        let root = support.appendingPathComponent("Prometheus/Validation", isDirectory: true)
        var report: [String: String] = [:]
        do {
            let url = root.appendingPathComponent("synthetic.aiff")
            let file = try AVAudioFile(forReading: url)
            let duration = Double(file.length) / file.processingFormat.sampleRate
            let bytes = Int64(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
            let envelope = CloudRecordingEnvelope(schemaVersion: 2, recordingID: UUID(), title: "Fixture sintética",
                createdAt: .now, startedAt: nil, endedAt: nil, duration: duration, state: "saved", notes: "",
                languageIdentifier: "pt-BR", captureSessionID: nil,
                audio: CloudAudioDescriptor(format: "aiff", totalBytes: bytes, duration: duration, checksum: nil,
                    artifacts: [CloudAudioArtifact(remoteName: "synthetic.aiff", checksum: nil, byteCount: bytes)]),
                transcript: nil, speakers: nil, analysis: nil)
            let engine = MacTranscriptionEngine(store: MacTranscriptionStore(root: root.appendingPathComponent("Checkpoints")))
            let result = try await engine.transcribe(envelope: envelope, url: url, progress: { _, _, _ in })
            let text = result.transcript.text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "pt-BR"))
            report = ["status": result.isComplete && text.contains("prometeu") && text.contains("reuniao") ? "passed" : "failed",
                "segments": String(result.transcript.segments.count), "duration": String(duration), "engine": result.transcript.engine]
        } catch { report = ["status": "failed", "error": error.localizedDescription] }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try? JSONSerialization.data(withJSONObject: report, options: [.sortedKeys, .prettyPrinted])
            .write(to: root.appendingPathComponent("speech-result.json"), options: .atomic)
    }
}
#endif
