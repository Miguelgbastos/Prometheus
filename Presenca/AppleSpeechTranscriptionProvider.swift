import Foundation
import Speech

nonisolated enum TranscriptionError: LocalizedError, Sendable {
    case unavailable
    case authorizationDenied
    case unsupportedLocale(Locale)
    case assetsNotReady(Locale)
    case insufficientContent
    case unreadableAudio
    case timedOut
    case serviceInterrupted
    case recognitionFailed
    case chunkFailed(current: Int, total: Int, reason: String)

    var errorDescription: String? {
        switch self {
        case .unavailable: "A transcrição local da Apple não está disponível neste dispositivo."
        case .authorizationDenied: "Permita Reconhecimento de Fala para o Prometheus nos Ajustes do iPhone."
        case .unsupportedLocale(let locale): "O idioma \(locale.identifier) não tem reconhecimento local instalado neste iPhone."
        case .assetsNotReady(let locale): "Os recursos locais para \(locale.identifier) ainda estão sendo preparados. Mantenha o iPhone conectado e tente novamente em instantes."
        case .insufficientContent: "A transcrição retornou conteúdo insuficiente para a duração do áudio. O áudio original foi preservado; tente processar novamente."
        case .unreadableAudio: "Não foi possível abrir o áudio original para transcrição."
        case .timedOut: "A transcrição local não respondeu no tempo esperado. O áudio original foi preservado; mantenha o Prometheus aberto e tente novamente."
        case .serviceInterrupted: "O reconhecimento de fala do iPhone foi interrompido. O progresso foi salvo e a transcrição pode continuar."
        case .recognitionFailed: "Não foi possível transcrever este trecho no iPhone. O áudio e o progresso já concluído foram preservados."
        case let .chunkFailed(current, total, reason): "Não foi possível concluir o trecho \(current) de \(total). \(reason)"
        }
    }
}

/// O reconhecimento da Apple só entrega um resultado final ou um erro. Como
/// isso pode não acontecer após uma suspensão do processo, o limite evita que
/// um job fique salvo como `processing` indefinidamente. O valor é proporcional
/// ao áudio, mas deliberadamente limitado para que uma reunião longa possa ser
/// retomada em vez de aparentar que o app ainda está trabalhando para sempre.
nonisolated enum TranscriptionTimeoutPolicy {
    static let minimum: TimeInterval = 5 * 60
    static let maximum: TimeInterval = 20 * 60

    static func timeout(forAudioDuration duration: TimeInterval) -> TimeInterval {
        let sanitizedDuration = duration.isFinite ? max(0, duration) : 0
        return min(maximum, max(minimum, sanitizedDuration * 1.5))
    }
}

/// Provider estritamente local. O `SpeechAnalyzer` novo encerrou o processo
/// deste aparelho durante `analyzeSequence`; aqui não há fallback de rede.
actor AppleSpeechTranscriptionProvider: TranscriptionProvider {
    private let engine: ChunkedTranscriptionEngine

    init(
        engine: ChunkedTranscriptionEngine = ChunkedTranscriptionEngine(
            recognizer: AppleSpeechChunkRecognizer(),
            materializer: SegmentedAudioChunkMaterializer()
        )
    ) {
        self.engine = engine
    }

    func transcribe(audio: AudioAssetDescriptor, locale: Locale?) async throws -> TranscriptDraft {
        try await transcribe(
            audio: audio,
            locale: locale,
            checkpoint: nil,
            progress: { _, _ in },
            checkpointUpdated: { _ in }
        )
    }

    func transcribe(
        audio: AudioAssetDescriptor,
        locale: Locale?,
        checkpoint: TranscriptionCheckpoint?,
        progress: @escaping @MainActor @Sendable (Double, String) -> Void,
        checkpointUpdated: @escaping @MainActor @Sendable (TranscriptionCheckpoint) throws -> Void
    ) async throws -> TranscriptDraft {
        await progress(0.05, "Preparando áudio local")
        let resolvedLocale = try await localLocale(requested: locale, progress: progress)

        guard await speechAuthorization() == .authorized else { throw TranscriptionError.authorizationDenied }
        guard let recognizer = SFSpeechRecognizer(locale: resolvedLocale), recognizer.isAvailable, recognizer.supportsOnDeviceRecognition else {
            throw TranscriptionError.unavailable
        }

        await progress(0.08, "Modelo local pronto")
        let output = try await engine.transcribe(
            audio: audio,
            locale: resolvedLocale,
            checkpoint: checkpoint,
            progress: progress,
            checkpointUpdated: checkpointUpdated
        )

        guard TranscriptionQualityPolicy.isUsable(
            text: output.text,
            segmentCount: output.segments.count,
            audioDuration: audio.duration
        ) else {
            throw TranscriptionError.insufficientContent
        }

        return TranscriptDraft(
            languageIdentifier: resolvedLocale.identifier(.bcp47),
            engine: "Apple Speech on-device",
            engineVersion: "iOS 27",
            text: output.text,
            segments: output.segments
        )
    }

    private func localLocale(
        requested: Locale?,
        progress: @escaping @MainActor @Sendable (Double, String) -> Void
    ) async throws -> Locale {
        let requested = requested ?? Locale(identifier: "pt-BR")
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: requested) else {
            throw TranscriptionError.unsupportedLocale(requested)
        }
        let transcriber = SpeechTranscriber(
            locale: locale,
            preset: .timeIndexedTranscriptionWithAlternatives
        )
        switch await AssetInventory.status(forModules: [transcriber]) {
        case .installed:
            return locale
        case .supported, .downloading:
            await progress(0.12, "Preparando recursos locais do idioma")
            _ = try await AssetInventory.reserve(locale: locale)
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                try await request.downloadAndInstall()
            }
            guard await AssetInventory.status(forModules: [transcriber]) == .installed else {
                throw TranscriptionError.assetsNotReady(locale)
            }
            return locale
        case .unsupported:
            throw TranscriptionError.unsupportedLocale(requested)
        @unknown default:
            throw TranscriptionError.unavailable
        }
    }

    private func speechAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        let status = SFSpeechRecognizer.authorizationStatus()
        guard status == .notDetermined else { return status }
        return await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
    }
}

actor AppleSpeechChunkRecognizer: SpeechChunkRecognizing {
    func recognize(
        audioURL: URL,
        locale: Locale,
        timeout: TimeInterval
    ) async throws -> RecognizedAudioChunk {
        guard let recognizer = SFSpeechRecognizer(locale: locale),
              recognizer.isAvailable,
              recognizer.supportsOnDeviceRecognition else {
            throw TranscriptionError.unavailable
        }
        let request = SFSpeechURLRecognitionRequest(url: audioURL)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false

        let box = RecognitionTaskBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                box.install(continuation: continuation)
                let task = recognizer.recognitionTask(with: request) { result, error in
                    if let error {
                        box.finish(.failure(error))
                    } else if let result, result.isFinal {
                        let transcription = result.bestTranscription
                        let segments = transcription.segments.map { segment in
                            TranscriptSegmentDraft(
                                startTime: segment.timestamp,
                                endTime: segment.timestamp + segment.duration,
                                text: segment.substring,
                                speakerID: nil,
                                confidence: Double(segment.confidence)
                            )
                        }
                        box.finish(.success(RecognizedAudioChunk(text: transcription.formattedString, segments: segments)))
                    }
                }
                box.install(task: task)
                box.startTimeout(after: timeout)
            }
        } onCancel: {
            box.cancel()
        }
    }

    private final class RecognitionTaskBox: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<RecognizedAudioChunk, Error>?
        private var task: SFSpeechRecognitionTask?
        private var timeoutWorkItem: DispatchWorkItem?
        private var finished = false

        func install(continuation: CheckedContinuation<RecognizedAudioChunk, Error>) {
            lock.lock()
            guard !finished else {
                lock.unlock()
                continuation.resume(throwing: CancellationError())
                return
            }
            self.continuation = continuation
            lock.unlock()
        }

        func install(task: SFSpeechRecognitionTask) {
            lock.lock()
            guard !finished else {
                lock.unlock()
                task.cancel()
                return
            }
            self.task = task
            lock.unlock()
        }

        func startTimeout(after interval: TimeInterval) {
            let workItem = DispatchWorkItem { [weak self] in
                self?.finish(.failure(TranscriptionError.timedOut))
            }
            lock.lock()
            guard !finished else {
                lock.unlock()
                return
            }
            timeoutWorkItem = workItem
            lock.unlock()
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + interval, execute: workItem)
        }

        func cancel() {
            lock.lock()
            guard !finished else {
                lock.unlock()
                return
            }
            finished = true
            let continuation = self.continuation
            let task = self.task
            let timeoutWorkItem = self.timeoutWorkItem
            self.continuation = nil
            self.task = nil
            self.timeoutWorkItem = nil
            lock.unlock()

            timeoutWorkItem?.cancel()
            task?.cancel()
            continuation?.resume(throwing: CancellationError())
        }

        func finish(_ result: Result<RecognizedAudioChunk, Error>) {
            lock.lock()
            guard !finished else {
                lock.unlock()
                return
            }
            finished = true
            let continuation = self.continuation
            let task = self.task
            let timeoutWorkItem = self.timeoutWorkItem
            self.continuation = nil
            self.task = nil
            self.timeoutWorkItem = nil
            lock.unlock()

            timeoutWorkItem?.cancel()
            if case .failure = result {
                task?.cancel()
            }
            continuation?.resume(with: result)
        }
    }
}

enum TranscriptionQualityPolicy {
    /// Uma reunião longa não pode ser considerada transcrita quando o motor
    /// devolve apenas um fragmento mínimo. Para clipes curtos, uma palavra é
    /// válida; para áudio com cinco minutos ou mais, exigimos mais de um trecho
    /// e conteúdo suficiente para não apresentar um falso "concluído".
    nonisolated static func isUsable(
        text: String,
        segmentCount: Int,
        audioDuration: TimeInterval
    ) -> Bool {
        let content = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty else { return false }
        guard audioDuration >= 5 * 60 else { return true }
        return content.count >= 20 && segmentCount >= 2
    }
}
