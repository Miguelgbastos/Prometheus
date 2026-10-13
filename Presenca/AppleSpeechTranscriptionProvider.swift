import Foundation
import Speech

enum TranscriptionError: LocalizedError {
    case unavailable
    case authorizationDenied
    case unsupportedLocale(Locale)
    case assetsNotReady(Locale)
    case insufficientContent
    case unreadableAudio
    case timedOut

    var errorDescription: String? {
        switch self {
        case .unavailable: "A transcrição local da Apple não está disponível neste dispositivo."
        case .authorizationDenied: "Permita Reconhecimento de Fala para o Prometheus nos Ajustes do iPhone."
        case .unsupportedLocale(let locale): "O idioma \(locale.identifier) não tem reconhecimento local instalado neste iPhone."
        case .assetsNotReady(let locale): "Os recursos locais para \(locale.identifier) ainda estão sendo preparados. Mantenha o iPhone conectado e tente novamente em instantes."
        case .insufficientContent: "A transcrição retornou conteúdo insuficiente para a duração do áudio. O áudio original foi preservado; tente processar novamente."
        case .unreadableAudio: "Não foi possível abrir o áudio original para transcrição."
        case .timedOut: "A transcrição local não respondeu no tempo esperado. O áudio original foi preservado; mantenha o Prometheus aberto e tente novamente."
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
    func transcribe(audio: AudioAssetDescriptor, locale: Locale?) async throws -> TranscriptDraft {
        try await transcribe(audio: audio, locale: locale) { _, _ in }
    }

    func transcribe(audio: AudioAssetDescriptor, locale: Locale?, progress: @escaping @Sendable (Double, String) -> Void) async throws -> TranscriptDraft {
        progress(0.05, "Preparando áudio local")
        let resolvedLocale = try await localLocale(requested: locale, progress: progress)
        let preparedAudio = try SegmentedAudioMaterializer.prepare(audio)
        defer { SegmentedAudioMaterializer.removeIfNeeded(preparedAudio) }

        guard await speechAuthorization() == .authorized else { throw TranscriptionError.authorizationDenied }
        guard let recognizer = SFSpeechRecognizer(locale: resolvedLocale), recognizer.isAvailable, recognizer.supportsOnDeviceRecognition else {
            throw TranscriptionError.unavailable
        }

        progress(0.35, "Modelo local pronto")
        let request = SFSpeechURLRecognitionRequest(url: preparedAudio.url)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        progress(0.55, "Analisando a fala")
        let result = try await recognize(
            request,
            using: recognizer,
            timeout: TranscriptionTimeoutPolicy.timeout(forAudioDuration: audio.duration)
        )
        progress(0.90, "Finalizando transcrição")

        let measuredDuration = RecordingFileManager.duration(of: preparedAudio.url) ?? audio.duration
        guard TranscriptionQualityPolicy.isUsable(
            text: result.text,
            segmentCount: result.segments.count,
            audioDuration: measuredDuration
        ) else {
            throw TranscriptionError.insufficientContent
        }

        progress(1, "Transcrição concluída")
        return TranscriptDraft(
            languageIdentifier: resolvedLocale.identifier(.bcp47),
            engine: "Apple Speech on-device",
            engineVersion: "iOS 27",
            text: result.text,
            segments: result.segments
        )
    }

    private func localLocale(
        requested: Locale?,
        progress: @escaping @Sendable (Double, String) -> Void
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
            progress(0.12, "Preparando recursos locais do idioma")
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

    private struct RecognitionPayload: Sendable {
        let text: String
        let segments: [TranscriptSegmentDraft]
    }

    private func recognize(
        _ request: SFSpeechURLRecognitionRequest,
        using recognizer: SFSpeechRecognizer,
        timeout: TimeInterval
    ) async throws -> RecognitionPayload {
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
                        box.finish(.success(RecognitionPayload(text: transcription.formattedString, segments: segments)))
                    }
                }
                box.install(task: task)
                box.startTimeout(after: timeout)
            }
        } onCancel: {
            box.cancel()
        }
    }

    /// A API de Speech não oferece um `async` cancelável. Esta ponte mantém a
    /// task viva, encerra a continuação uma única vez e faz o timeout/cancelamento
    /// chegar ao coordenador como um erro recuperável.
    private final class RecognitionTaskBox: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<RecognitionPayload, Error>?
        private var task: SFSpeechRecognitionTask?
        private var timeoutWorkItem: DispatchWorkItem?
        private var finished = false

        func install(continuation: CheckedContinuation<RecognitionPayload, Error>) {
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

        func finish(_ result: Result<RecognitionPayload, Error>) {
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
