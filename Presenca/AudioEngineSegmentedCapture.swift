import AVFAudio
import Foundation

/// Núcleo opt-in da migração de captura. Mantém um único tap durante toda a
/// sessão e delega o rollover exclusivamente ao `SegmentWriter`.
///
/// Ainda não substitui o caminho M4A de produção: a troca depende de uma
/// validação física de que o input entregue áudio não silencioso neste iPhone.
@MainActor
final class AudioEngineSegmentedCapture {
    struct CompletedCapture: Sendable {
        let directory: URL
        let timeline: AudioTimeline
    }

    private let engine = AVAudioEngine()
    private let configuration: RecordingConfiguration
    private var writer: SegmentWriter?
    private var inputNode: AVAudioInputNode?
    private var manifestCheckpoint: CaptureManifestCheckpoint?
    private var tapInstalled = false
    private let inputLevelMeter = AudioInputLevelMeter()

    init(configuration: RecordingConfiguration = .default) {
        self.configuration = configuration
    }

    /// Cria um diretório de sessão antes de o motor iniciar. O tap permanece
    /// instalado durante rollovers; somente o arquivo em escrita é trocado.
    func start(sessionID: UUID, directory: URL) throws {
        guard writer == nil else { throw RecordingError.couldNotStart }

        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw RecordingError.couldNotStart
        }

        let writer = SegmentWriter(
            directory: directory,
            format: format,
            configuration: configuration,
            sessionID: sessionID
        )
        let checkpoint = CaptureManifestCheckpoint(
            destination: directory.appendingPathComponent("manifest.json")
        )

        try input.installAudioTap(
            onBus: 0,
            bufferSize: 4_096,
            format: format
        ) { [writer, checkpoint, inputLevelMeter] buffer, _ in
            do {
                inputLevelMeter.update(buffer)
                let finalized = try writer.append(buffer)
                guard !finalized.isEmpty else { return }
                // A escrita do manifesto não acontece no callback de áudio.
                let manifest = try writer.manifest()
                Task { await checkpoint.schedule(manifest) }
            } catch {
                // O erro será observado na parada/recovery pelo manifesto e
                // pelos arquivos existentes. O callback nunca encerra o motor
                // ou remove o tap no meio de um buffer.
            }
        }
        tapInstalled = true
        self.writer = writer
        inputNode = input
        manifestCheckpoint = checkpoint

        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            tapInstalled = false
            self.writer = nil
            inputNode = nil
            manifestCheckpoint = nil
            throw error
        }
    }

    func pause() {
        guard engine.isRunning else { return }
        engine.pause()
    }

    var elapsed: TimeInterval {
        writer?.capturedDuration ?? 0
    }

    /// Leitura para a interface. O nível é calculado no tap a partir do PCM,
    /// em vez de depender do medidor exclusivo do `AVAudioRecorder`.
    var inputLevel: Float {
        inputLevelMeter.value
    }

    func resume() throws {
        guard !engine.isRunning else { return }
        try engine.start()
    }

    /// Fecha o arquivo em uso, promove-o atomicamente e só então grava o
    /// manifesto final. O scanner continua sendo a autoridade após crash.
    func stop() async throws -> CompletedCapture {
        guard let writer, let checkpoint = manifestCheckpoint else {
            throw RecordingError.couldNotStart
        }

        engine.stop()
        if tapInstalled {
            inputNode?.removeTap(onBus: 0)
            tapInstalled = false
        }
        let segments = try writer.finish()
        let manifest = try writer.manifest()
        try await checkpoint.flush(manifest)
        let timeline = try AudioTimeline(
            sampleRate: manifest.sampleRate,
            segments: segments,
            interruptions: manifest.interruptions
        )
        let directory = try RecordingFileManager.reportsDirectory(for: manifest.sessionID)
        self.writer = nil
        inputNode = nil
        manifestCheckpoint = nil
        return CompletedCapture(directory: directory, timeline: timeline)
    }
}

/// Mantém apenas um valor agregado do último buffer para a interface. Não
/// preserva PCM e não executa I/O no callback do tap.
nonisolated final class AudioInputLevelMeter: @unchecked Sendable {
    private let lock = NSLock()
    private var storedValue: Float = 0

    var value: Float {
        lock.lock()
        defer { lock.unlock() }
        return storedValue
    }

    func update(_ buffer: AVReadOnlyAudioPCMBuffer) {
        guard buffer.frameLength > 0 else { return }
        let frameLength = Int(buffer.frameLength)
        let commonFormat = buffer.format.commonFormat
        let meanSquare: Double = buffer.withUnsafeAudioBufferList { list in
            guard list.pointee.mNumberBuffers > 0 else { return 0 }
            let audioBuffer = list.pointee.mBuffers
            guard let data = audioBuffer.mData else { return 0 }

            switch commonFormat {
            case .pcmFormatFloat32:
                let count = min(frameLength, Int(audioBuffer.mDataByteSize) / MemoryLayout<Float>.stride)
                guard count > 0 else { return 0 }
                let samples = data.assumingMemoryBound(to: Float.self)
                var total = 0.0
                for index in 0..<count {
                    let sample = Double(samples[index])
                    total += sample * sample
                }
                return total / Double(count)
            case .pcmFormatFloat64:
                let count = min(frameLength, Int(audioBuffer.mDataByteSize) / MemoryLayout<Double>.stride)
                guard count > 0 else { return 0 }
                let samples = data.assumingMemoryBound(to: Double.self)
                var total = 0.0
                for index in 0..<count {
                    let sample = samples[index]
                    total += sample * sample
                }
                return total / Double(count)
            case .pcmFormatInt16:
                let count = min(frameLength, Int(audioBuffer.mDataByteSize) / MemoryLayout<Int16>.stride)
                guard count > 0 else { return 0 }
                let samples = data.assumingMemoryBound(to: Int16.self)
                var total = 0.0
                for index in 0..<count {
                    let sample = Double(samples[index]) / Double(Int16.max)
                    total += sample * sample
                }
                return total / Double(count)
            case .pcmFormatInt32:
                let count = min(frameLength, Int(audioBuffer.mDataByteSize) / MemoryLayout<Int32>.stride)
                guard count > 0 else { return 0 }
                let samples = data.assumingMemoryBound(to: Int32.self)
                var total = 0.0
                for index in 0..<count {
                    let sample = Double(samples[index]) / Double(Int32.max)
                    total += sample * sample
                }
                return total / Double(count)
            case .otherFormat:
                return 0
            @unknown default:
                return 0
            }
        }
        let level = Self.normalizedLevel(rms: sqrt(meanSquare))
        lock.lock()
        storedValue = level
        lock.unlock()
    }

    static func normalizedLevel(rms: Double) -> Float {
        let decibels = 20 * log10(max(rms, 0.000_001))
        let clamped = max(-60, min(0, decibels))
        return Float(sqrt(pow(10, clamped / 20)))
    }
}

/// Serializa o manifesto fora do callback do tap. Várias finalizações próximas
/// podem ser coalescidas, mas `flush` sempre persiste o estado final.
actor CaptureManifestCheckpoint {
    private let destination: URL
    private var isClosed = false

    init(destination: URL) {
        self.destination = destination
    }

    func schedule(_ manifest: CaptureManifest) {
        guard !isClosed else { return }
        try? AtomicManifestWriter.write(manifest, to: destination)
    }

    func flush(_ manifest: CaptureManifest) async throws {
        isClosed = true
        try AtomicManifestWriter.write(manifest, to: destination)
    }
}
