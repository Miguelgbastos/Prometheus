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

    init(configuration: RecordingConfiguration = .default) {
        self.configuration = configuration
    }

    /// Cria um diretório de sessão antes de o motor iniciar. O tap permanece
    /// instalado durante rollovers; somente o arquivo em escrita é trocado.
    func start(sessionID: UUID) throws -> URL {
        guard writer == nil else { throw RecordingError.couldNotStart }

        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw RecordingError.couldNotStart
        }

        let directory = try RecordingFileManager.makeSessionDirectory(sessionID: sessionID)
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
        ) { [writer, checkpoint] buffer, _ in
            do {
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
            return directory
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
