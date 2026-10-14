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

/// Extrai somente a janela pedida pelo reconhecedor. Diferentemente de
/// `prepare`, nunca concatena uma reunião inteira: no máximo um trecho curto
/// descartável existe no cache, inclusive para capturas antigas em M4A.
actor SegmentedAudioChunkMaterializer: AudioChunkMaterializing {
    func materialize(
        audio: AudioAssetDescriptor,
        chunk: TranscriptionChunk
    ) async throws -> MaterializedAudioChunk {
        let sourceURLs = try sourceURLs(for: audio.url)
        guard let firstURL = sourceURLs.first else {
            throw SegmentedAudioMaterializer.Error.noSegments
        }

        let firstFile = try AVAudioFile(forReading: firstURL)
        let format = firstFile.processingFormat
        let sampleRate = format.sampleRate
        guard sampleRate > 0 else { throw TranscriptionError.unreadableAudio }

        let outputURL = try makeOutputURL(index: chunk.index)
        do {
            let output = try AVAudioFile(
                forWriting: outputURL,
                settings: format.settings,
                commonFormat: format.commonFormat,
                interleaved: format.isInterleaved
            )
            let requestedStart = Int64((chunk.audioStart * sampleRate).rounded(.down))
            let requestedEnd = Int64((chunk.end * sampleRate).rounded(.up))
            var globalStart: Int64 = 0
            var writtenFrames: Int64 = 0

            for sourceURL in sourceURLs {
                let source = try AVAudioFile(forReading: sourceURL)
                let sourceFormat = source.processingFormat
                guard abs(sourceFormat.sampleRate - sampleRate) < 0.001,
                      sourceFormat.channelCount == format.channelCount,
                      sourceFormat.commonFormat == format.commonFormat,
                      sourceFormat.isInterleaved == format.isInterleaved else {
                    throw SegmentedAudioMaterializer.Error.incompatibleSegment(sourceURL.lastPathComponent)
                }

                let globalEnd = globalStart + source.length
                let intersectionStart = max(globalStart, requestedStart)
                let intersectionEnd = min(globalEnd, requestedEnd)
                if intersectionStart < intersectionEnd {
                    source.framePosition = intersectionStart - globalStart
                    var remaining = intersectionEnd - intersectionStart
                    while remaining > 0 {
                        let frameCount = AVAudioFrameCount(min(Int64(8_192), remaining))
                        guard let buffer = AVAudioPCMBuffer(
                            pcmFormat: sourceFormat,
                            frameCapacity: frameCount
                        ) else {
                            throw TranscriptionError.unreadableAudio
                        }
                        try source.read(into: buffer, frameCount: frameCount)
                        guard buffer.frameLength > 0 else { break }
                        try output.write(from: buffer)
                        let read = Int64(buffer.frameLength)
                        remaining -= read
                        writtenFrames += read
                    }
                }
                globalStart = globalEnd
                if globalStart >= requestedEnd { break }
            }

            guard writtenFrames > 0 else { throw TranscriptionError.unreadableAudio }
            return MaterializedAudioChunk(url: outputURL, shouldRemoveAfterUse: true)
        } catch {
            try? FileManager.default.removeItem(at: outputURL)
            throw error
        }
    }

    func remove(_ chunk: MaterializedAudioChunk) async {
        guard chunk.shouldRemoveAfterUse else { return }
        try? FileManager.default.removeItem(at: chunk.url)
    }

    private func sourceURLs(for url: URL) throws -> [URL] {
        var isDirectory = ObjCBool(false)
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            throw SegmentedAudioMaterializer.Error.missingAudio
        }
        guard isDirectory.boolValue else { return [url] }

        let manifestURL = url.appendingPathComponent("manifest.json")
        guard let manifest = try? AtomicManifestWriter.read(from: manifestURL) else {
            throw SegmentedAudioMaterializer.Error.missingManifest
        }
        let segments = manifest.finalizedSegments.sorted { $0.sequence < $1.sequence }
        guard !segments.isEmpty else { throw SegmentedAudioMaterializer.Error.noSegments }
        return segments.map { url.appendingPathComponent($0.fileName) }
    }

    private func makeOutputURL(index: Int) throws -> URL {
        let root = try FileManager.default.url(
            for: .cachesDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        ).appendingPathComponent("TranscriptionChunks", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root.appendingPathComponent("chunk-\(index)-\(UUID().uuidString).caf")
    }
}

nonisolated enum AudioSilencePolicy {
    /// Aproximadamente -48 dBFS. Mantemos uma margem conservadora para não
    /// descartar fala baixa; o Speech ainda decide nos casos limítrofes.
    static let maximumSilentRMS: Double = 0.004

    static func isSilent(sumOfSquares: Double, sampleCount: Int64) -> Bool {
        guard sampleCount > 0 else { return true }
        return sqrt(sumOfSquares / Double(sampleCount)) < maximumSilentRMS
    }
}

actor AVAudioFileEnergyMeter: AudioEnergyMeasuring {
    func isSilent(audioURL: URL) async throws -> Bool {
        let file = try AVAudioFile(forReading: audioURL)
        let format = file.processingFormat
        guard format.commonFormat == .pcmFormatFloat32,
              !format.isInterleaved else {
            // Formatos inesperados seguem para o reconhecedor; nunca tratamos
            // incapacidade de medir como prova de silêncio.
            return false
        }

        var foundFrames = false
        while true {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8_192) else {
                return false
            }
            try file.read(into: buffer, frameCount: buffer.frameCapacity)
            guard buffer.frameLength > 0 else { break }
            foundFrames = true
            guard let channels = buffer.floatChannelData else { return false }

            var sumOfSquares = 0.0
            for channel in 0..<Int(format.channelCount) {
                let samples = channels[channel]
                for frame in 0..<Int(buffer.frameLength) {
                    let value = Double(samples[frame])
                    sumOfSquares += value * value
                }
            }
            let sampleCount = Int64(buffer.frameLength) * Int64(format.channelCount)
            if !AudioSilencePolicy.isSilent(
                sumOfSquares: sumOfSquares,
                sampleCount: sampleCount
            ) {
                return false
            }
        }
        return foundFrames
    }
}

nonisolated enum TranscriptionTemporaryFileCleanup {
    static func cleanupOrphans() {
        guard let caches = try? FileManager.default.url(
            for: .cachesDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        ) else { return }
        cleanup(
            directories: [
                caches.appendingPathComponent("TranscriptionChunks", isDirectory: true),
                caches.appendingPathComponent("TranscriptionInput", isDirectory: true)
            ]
        )
    }

    static func cleanup(directories: [URL]) {
        for directory in directories
        where FileManager.default.fileExists(atPath: directory.path) {
            try? FileManager.default.removeItem(at: directory)
        }
    }
}
