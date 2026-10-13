import AVFAudio
import Foundation

/// Prepara uma entrada descartável para consumidores que aceitam apenas um
/// arquivo de áudio. Os CAFs de captura nunca são editados, movidos ou
/// reencodados: a cópia linear é criada somente para o processamento local e
/// removida imediatamente após o uso.
nonisolated enum SegmentedAudioMaterializer {
    struct PreparedAudio {
        let url: URL
        let shouldRemoveAfterUse: Bool
    }

    enum Error: LocalizedError {
        case missingAudio
        case missingManifest
        case noSegments
        case incompatibleSegment(String)

        var errorDescription: String? {
            switch self {
            case .missingAudio: "O áudio original não está disponível neste aparelho."
            case .missingManifest: "Não foi possível localizar a timeline segura da gravação."
            case .noSegments: "A gravação não contém segmentos de áudio finalizados."
            case .incompatibleSegment(let file): "O segmento \(file) tem um formato incompatível com a gravação."
            }
        }
    }

    static func prepare(_ descriptor: AudioAssetDescriptor) throws -> PreparedAudio {
        var isDirectory = ObjCBool(false)
        guard FileManager.default.fileExists(atPath: descriptor.url.path, isDirectory: &isDirectory) else {
            throw Error.missingAudio
        }
        guard isDirectory.boolValue else {
            return PreparedAudio(url: descriptor.url, shouldRemoveAfterUse: false)
        }

        let manifestURL = descriptor.url.appendingPathComponent("manifest.json")
        guard let manifest = try? AtomicManifestWriter.read(from: manifestURL) else {
            throw Error.missingManifest
        }
        let segments = manifest.finalizedSegments.sorted { $0.sequence < $1.sequence }
        guard let firstSegment = segments.first else { throw Error.noSegments }

        let firstURL = descriptor.url.appendingPathComponent(firstSegment.fileName)
        // A maior parte das reuniões curtas possui somente um CAF. Nesse caso
        // o próprio segmento é uma entrada válida para player e SpeechAnalyzer;
        // evitar uma cópia reduz pontos de falha e preserva o caminho original.
        guard segments.count > 1 else {
            guard FileManager.default.fileExists(atPath: firstURL.path) else { throw Error.missingAudio }
            return PreparedAudio(url: firstURL, shouldRemoveAfterUse: false)
        }
        let firstFile = try AVAudioFile(forReading: firstURL)
        let format = firstFile.processingFormat
        let outputURL = try makeOutputURL()

        do {
            let output = try AVAudioFile(
                forWriting: outputURL,
                settings: format.settings,
                commonFormat: format.commonFormat,
                interleaved: format.isInterleaved
            )
            for segment in segments {
                let sourceURL = descriptor.url.appendingPathComponent(segment.fileName)
                let source = try AVAudioFile(forReading: sourceURL)
                let sourceFormat = source.processingFormat
                guard abs(sourceFormat.sampleRate - format.sampleRate) < 0.001,
                      sourceFormat.channelCount == format.channelCount else {
                    throw Error.incompatibleSegment(segment.fileName)
                }

                let buffer = AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: 8_192)!
                while true {
                    try source.read(into: buffer, frameCount: buffer.frameCapacity)
                    guard buffer.frameLength > 0 else { break }
                    try output.write(from: buffer)
                }
            }
            return PreparedAudio(url: outputURL, shouldRemoveAfterUse: true)
        } catch {
            try? FileManager.default.removeItem(at: outputURL)
            throw error
        }
    }

    static func removeIfNeeded(_ audio: PreparedAudio) {
        guard audio.shouldRemoveAfterUse else { return }
        try? FileManager.default.removeItem(at: audio.url)
    }

    private static func makeOutputURL() throws -> URL {
        let root = try FileManager.default.url(
            for: .cachesDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        ).appendingPathComponent("TranscriptionInput", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root.appendingPathComponent("input-\(UUID().uuidString).caf")
    }
}
