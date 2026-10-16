import AVFAudio
import Foundation

/// Escreve PCM em arquivos CAF. O tap permanece contínuo: o rollover só troca
/// o arquivo antes de aceitar o próximo buffer, sem parar engine ou tap.
nonisolated final class SegmentWriter: @unchecked Sendable {
    private let directory: URL
    private let format: AVAudioFormat
    private let configuration: RecordingConfiguration
    private let sessionID: UUID
    private let lock = NSLock()

    private var file: AVAudioFile?
    private var currentSequence = 0
    private var currentFrameCount: Int64 = 0
    private var currentStartSample: Int64 = 0
    private var totalSampleCount: Int64 = 0
    private var finalizedSegments: [AudioSegment] = []
    private var interruptions: [AudioInterruption] = []

    var capturedDuration: TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        guard format.sampleRate > 0 else { return 0 }
        return Double(totalSampleCount) / format.sampleRate
    }

    init(directory: URL, format: AVAudioFormat, configuration: RecordingConfiguration = .default, sessionID: UUID) {
        self.directory = directory
        self.format = format
        self.configuration = configuration
        self.sessionID = sessionID
    }

    /// Retorna os segmentos que foram finalizados pelo rollover deste buffer.
    func append(_ buffer: AVReadOnlyAudioPCMBuffer) throws -> [AudioSegment] {
        lock.lock()
        defer { lock.unlock() }

        guard buffer.frameLength > 0 else { return [] }
        var closed: [AudioSegment] = []
        let incomingFrames = Int64(buffer.frameLength)
        let targetFrames = configuration.targetFrameCount(sampleRate: format.sampleRate)

        if file == nil {
            try openNextSegment()
        } else if currentFrameCount > 0, currentFrameCount + incomingFrames > targetFrames {
            closed.append(try closeCurrentSegment())
            try openNextSegment()
        }

        guard let file else { throw RecordingError.couldNotStart }
        try file.write(from: buffer)
        currentFrameCount += incomingFrames
        totalSampleCount += incomingFrames
        return closed
    }

    func finish() throws -> [AudioSegment] {
        lock.lock()
        defer { lock.unlock() }
        guard file != nil, currentFrameCount > 0 else { return finalizedSegments }
        _ = try closeCurrentSegment()
        return finalizedSegments
    }

    /// Fecha somente o arquivo que está ativo. O próximo buffer abrirá outro
    /// segmento, mantendo a mesma timeline e o mesmo tap do AVAudioEngine.
    @discardableResult
    func finalizeActiveSegment() throws -> AudioSegment? {
        lock.lock()
        defer { lock.unlock() }
        guard file != nil, currentFrameCount > 0 else { return nil }
        return try closeCurrentSegment()
    }

    func manifest() throws -> CaptureManifest {
        lock.lock()
        defer { lock.unlock() }
        let timeline = try AudioTimeline(sampleRate: format.sampleRate, segments: finalizedSegments, interruptions: interruptions)
        return CaptureManifest(sessionID: sessionID, sampleRate: timeline.sampleRate, finalizedSegments: timeline.segments, interruptions: timeline.interruptions)
    }

    func recordInterruption(reason: String, recoveryAttempted: Bool, recovered: Bool) {
        lock.lock()
        defer { lock.unlock() }
        interruptions.append(AudioInterruption(
            reason: reason,
            previousSegmentSequence: finalizedSegments.last?.sequence,
            recoveryAttempted: recoveryAttempted,
            recovered: recovered
        ))
    }

    private func openNextSegment() throws {
        currentSequence += 1
        currentStartSample = totalSampleCount
        currentFrameCount = 0
        let temporaryURL = RecordingFileManager.segmentTemporaryURL(sequence: currentSequence, in: directory)
        file = try AVAudioFile(forWriting: temporaryURL, settings: format.settings, commonFormat: format.commonFormat, interleaved: format.isInterleaved)
    }

    @discardableResult
    private func closeCurrentSegment() throws -> AudioSegment {
        guard let currentFile = file else { throw RecordingError.couldNotStart }
        let temporaryURL = RecordingFileManager.segmentTemporaryURL(sequence: currentSequence, in: directory)
        let finalURL = RecordingFileManager.segmentURL(sequence: currentSequence, in: directory)
        // Liberar AVAudioFile fecha o container antes de fsync + rename. Nunca
        // escrever no arquivo que já ganhou o nome definitivo.
        file = nil
        withExtendedLifetime(currentFile) {}
        try AtomicSegmentFinalizer.finalize(temporaryURL: temporaryURL, destinationURL: finalURL)
        let segment = try AudioSegment(
            sequence: currentSequence,
            fileName: finalURL.lastPathComponent,
            firstSample: currentStartSample,
            lastSample: currentStartSample + currentFrameCount - 1,
            state: .finalized,
            fileSize: Int64((try? finalURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        )
        finalizedSegments.append(segment)
        return segment
    }
}
