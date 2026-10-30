import AVFoundation
import Foundation

/// Somente áudio sintético passado explicitamente na linha de comando.
/// Executa SpeechAnalyzer real e verifica palavras conhecidas do teste.
@main
struct MacSpeechLiveCheck {
    static func main() async throws {
        guard CommandLine.arguments.count == 2 else { fatalError("Informe o caminho do áudio sintético") }
        let url = URL(fileURLWithPath: CommandLine.arguments[1])
        let file = try AVAudioFile(forReading: url)
        let duration = Double(file.length) / file.processingFormat.sampleRate
        let bytes = Int64(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        let envelope = CloudRecordingEnvelope(schemaVersion: 2, recordingID: UUID(), title: "Áudio sintético de teste",
            createdAt: .now, startedAt: nil, endedAt: nil, duration: duration, state: "saved", notes: "",
            languageIdentifier: "pt-BR", captureSessionID: nil,
            audio: CloudAudioDescriptor(format: "aiff", totalBytes: bytes, duration: duration, checksum: nil,
                artifacts: [CloudAudioArtifact(remoteName: "fixture.aiff", checksum: nil, byteCount: bytes)]),
            transcript: nil, speakers: nil, analysis: nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("prometheus-speech-live-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        print("Recursos:", await MacAppleSpeechRecognizer.resourceStatus(locale: "pt-BR"))
        let engine = MacTranscriptionEngine(store: MacTranscriptionStore(root: root))
        let result = try await engine.transcribe(envelope: envelope, url: url) { done, total, message in
            print("\(done)/\(total):", message)
        }
        print("Transcrição sintética:", result.transcript.text)
        let normalized = result.transcript.text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "pt-BR"))
        precondition(result.isComplete && normalized.contains("prometeu") && normalized.contains("reuniao"))
        precondition(result.transcript.segments.allSatisfy { $0.startTime >= 0 && $0.endTime <= duration })
        print("PASS: SpeechAnalyzer pt-BR real, arquivo sintético transcrito e timestamps dentro da duração.")
    }
}
