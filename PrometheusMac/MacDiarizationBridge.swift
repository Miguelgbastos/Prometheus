import AVFoundation
import Foundation

// Contratos mínimos do adaptador macOS. O motor, clustering, identidade global
// e política conservadora são o MESMO OnDeviceDiarization.swift do iPhone,
// incluído no alvo Mac, sem compilar captura ou SwiftData no companion.
nonisolated struct AudioAssetDescriptor: Sendable, Equatable {
    let url: URL
    let duration: TimeInterval
    let format: String
}
nonisolated struct DiarizationProviderDescriptor: Sendable, Equatable, Codable {
    let name: String
    let version: String
}
nonisolated protocol DiarizationProvider: Sendable {
    var descriptor: DiarizationProviderDescriptor { get }
    func diarize(audio: AudioAssetDescriptor) async throws -> DiarizationDraft
}
nonisolated struct DiarizationDraft: Sendable, Equatable, Codable {
    let segments: [DiarizationSegmentDraft]
}
nonisolated struct DiarizationSegmentDraft: Sendable, Equatable, Codable {
    let speakerID: UUID
    let startTime: TimeInterval
    let endTime: TimeInterval
    let confidence: Double?
}
nonisolated struct TranscriptSegmentDraft: Sendable, Equatable, Codable {
    let startTime: TimeInterval
    let endTime: TimeInterval
    let text: String
    let speakerID: UUID?
    let confidence: Double?
}
nonisolated struct TranscriptionChunk: Codable, Sendable, Equatable, Identifiable {
    let index: Int
    let audioStart: TimeInterval
    let contentStart: TimeInterval
    let end: TimeInterval
    var id: Int { index }
    var duration: TimeInterval { max(0, end - audioStart) }
}
nonisolated struct TranscriptionChunkingPolicy: Sendable, Equatable {
    let chunkDuration: TimeInterval
    let overlap: TimeInterval
    func chunks(for duration: TimeInterval) -> [TranscriptionChunk] {
        guard duration.isFinite, duration > 0, duration <= 604_800,
              chunkDuration.isFinite, chunkDuration > 0 else { return [] }
        return (0..<max(1, Int(ceil(duration / chunkDuration)))).map { index in
            let start = Double(index) * chunkDuration
            return .init(index: index, audioStart: max(0, start - (index == 0 ? 0 : overlap)),
                contentStart: start, end: min(duration, start + chunkDuration))
        }
    }
}
nonisolated struct MaterializedAudioChunk: Sendable, Equatable {
    let url: URL
    let shouldRemoveAfterUse: Bool
}

/// Adaptador de entrada: cópia descartável de uma janela do M4A baixado.
/// O arquivo original só é aberto para leitura; o buffer é limitado.
actor SegmentedAudioChunkMaterializer {
    func materialize(audio: AudioAssetDescriptor, chunk: TranscriptionChunk) throws -> MaterializedAudioChunk {
        guard chunk.audioStart.isFinite, chunk.end.isFinite, chunk.audioStart >= 0,
              chunk.end > chunk.audioStart, chunk.duration <= 620.01 else { throw MacTranscriptionError.audioUnavailable }
        let source = try AVAudioFile(forReading: audio.url)
        let rate = source.processingFormat.sampleRate
        guard rate.isFinite, rate > 0 else { throw MacTranscriptionError.audioUnavailable }
        let start = AVAudioFramePosition((chunk.audioStart * rate).rounded(.down))
        let end = min(source.length, AVAudioFramePosition((chunk.end * rate).rounded(.up)))
        guard end > start else { throw MacTranscriptionError.audioUnavailable }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("diarization-window-\(UUID()).caf")
        do {
            let format = source.processingFormat
            let output = try AVAudioFile(forWriting: url, settings: format.settings,
                commonFormat: format.commonFormat, interleaved: format.isInterleaved)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8_192) else {
                throw MacTranscriptionError.audioUnavailable
            }
            source.framePosition = start
            var remaining = end - start
            while remaining > 0 {
                try Task.checkCancellation()
                try source.read(into: buffer, frameCount: AVAudioFrameCount(min(remaining, 8_192)))
                guard buffer.frameLength > 0 else { throw MacTranscriptionError.audioUnavailable }
                try output.write(from: buffer)
                remaining -= AVAudioFramePosition(buffer.frameLength)
            }
            return .init(url: url, shouldRemoveAfterUse: true)
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }
    func remove(_ chunk: MaterializedAudioChunk) {
        guard chunk.shouldRemoveAfterUse else { return }
        try? FileManager.default.removeItem(at: chunk.url)
    }
}
