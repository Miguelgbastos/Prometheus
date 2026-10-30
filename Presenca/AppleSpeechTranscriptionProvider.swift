import AVFAudio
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
    case diarizationFailed
    case diarizationModelsUnavailable
    case chunkFailed(current: Int, total: Int, reason: String, retryable: Bool)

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
        case .diarizationFailed: "Não foi possível concluir a identificação local de falantes. O progresso foi preservado para tentar novamente."
        case .diarizationModelsUnavailable: "Conecte ao Wi‑Fi para baixar os modelos locais de identificação de falantes. A tentativa será retomada depois."
        case let .chunkFailed(current, total, reason, _): "Não foi possível concluir o trecho \(current) de \(total). \(reason)"
        }
    }

    var isRetryable: Bool {
        switch self {
        case .serviceInterrupted, .timedOut, .diarizationFailed, .diarizationModelsUnavailable:
            true
        case .chunkFailed(_, _, _, let retryable):
            retryable
        default:
            false
        }
    }
}

/// O reconhecimento da Apple só entrega um resultado final ou um erro. Como
/// isso pode não acontecer após uma suspensão do processo, o limite evita que
/// um job fique salvo como `processing` indefinidamente. O valor é proporcional
/// ao áudio, mas deliberadamente limitado para que uma reunião longa possa ser
/// retomada em vez de aparentar que o app ainda está trabalhando para sempre.
nonisolated enum TranscriptionTimeoutPolicy {
    static let minimum: TimeInterval = 30
    static let maximum: TimeInterval = 3 * 60

    static func timeout(forAudioDuration duration: TimeInterval) -> TimeInterval {
        let sanitizedDuration = duration.isFinite ? max(0, duration) : 0
        return min(maximum, max(minimum, sanitizedDuration * 2))
    }
}

nonisolated enum SpeechProviderStrategy: Sendable, Equatable {
    case speechRecognizer
    case speechAnalyzerWithFallback

    static func selected(useSpeechAnalyzer: Bool) -> Self {
        useSpeechAnalyzer ? .speechAnalyzerWithFallback : .speechRecognizer
    }
}

nonisolated enum SpeechProviderMetadata {
    static func summary(
        providers: Set<SpeechRecognitionProviderDescriptor>,
        osVersion: String
    ) -> SpeechRecognitionProviderDescriptor {
        let sorted = providers.sorted { $0.name < $1.name }
        guard !sorted.isEmpty else {
            return SpeechRecognitionProviderDescriptor(
                name: "Apple Speech on-device",
                version: osVersion
            )
        }
        return SpeechRecognitionProviderDescriptor(
            name: sorted.map(\.name).joined(separator: " + "),
            version: sorted.map(\.version).joined(separator: " + ")
        )
    }
}

/// Provider estritamente local. O `SpeechAnalyzer` novo encerrou o processo
/// deste aparelho durante `analyzeSequence`; aqui não há fallback de rede.
actor AppleSpeechTranscriptionProvider: TranscriptionProvider {
    private let engine: ChunkedTranscriptionEngine
    private let useSpeechAnalyzer: Bool

    init(
        engine: ChunkedTranscriptionEngine? = nil,
        useSpeechAnalyzer: Bool = UserDefaults.standard.bool(forKey: "useSpeechAnalyzer")
    ) {
        self.useSpeechAnalyzer = useSpeechAnalyzer
        if let engine {
            self.engine = engine
        } else {
            let legacy = AppleSpeechChunkRecognizer()
            let recognizer: any SpeechChunkRecognizing
            switch SpeechProviderStrategy.selected(useSpeechAnalyzer: useSpeechAnalyzer) {
            case .speechAnalyzerWithFallback:
                recognizer = FallbackSpeechChunkRecognizer(
                    primary: SpeechAnalyzerChunkRecognizer(),
                    fallback: legacy
                )
            case .speechRecognizer:
                recognizer = legacy
            }
            self.engine = ChunkedTranscriptionEngine(
                recognizer: recognizer,
                materializer: SegmentedAudioChunkMaterializer()
            )
        }
    }

    func transcribe(audio: AudioAssetDescriptor, locale: Locale?) async throws -> TranscriptDraft {
        try await transcribe(
            audio: audio,
            locale: locale,
            checkpoint: nil,
            progress: { _, _ in },
            checkpointUpdated: { _ in },
            liveResult: { _ in }
        )
    }

    func transcribe(
        audio: AudioAssetDescriptor,
        locale: Locale?,
        checkpoint: TranscriptionCheckpoint?,
        progress: @escaping @Sendable (Double, String) async -> Void,
        checkpointUpdated: @escaping @Sendable (TranscriptionCheckpoint) async throws -> Void,
        liveResult: @escaping @Sendable (RecognizedAudioChunk) async -> Void = { _ in },
        stageUpdated: @escaping @Sendable (ProcessingStepProgress.Stage) async -> Void = { _ in }
    ) async throws -> TranscriptDraft {
        await stageUpdated(.preparing)
        await progress(0, "Preparando áudio local")
        let resolvedLocale = try await resolvedLocale(requested: locale, progress: progress)

        guard await speechAuthorization() == .authorized else { throw TranscriptionError.authorizationDenied }

        await progress(0, "Modelo local pronto")
        await stageUpdated(.transcription)
        let output = try await engine.transcribe(
            audio: audio,
            locale: resolvedLocale,
            checkpoint: checkpoint,
            progress: progress,
            checkpointUpdated: checkpointUpdated,
            liveResult: liveResult
        )

        guard TranscriptionQualityPolicy.isUsable(
            text: output.text,
            segmentCount: output.segments.count,
            audioDuration: audio.duration
        ) else {
            throw TranscriptionError.insufficientContent
        }

        let provider = SpeechProviderMetadata.summary(
            providers: output.providers,
            osVersion: ProcessInfo.processInfo.operatingSystemVersionString
        )
        return TranscriptDraft(
            languageIdentifier: resolvedLocale.identifier(.bcp47),
            engine: provider.name,
            engineVersion: provider.version,
            text: output.text,
            segments: output.segments
        )
    }

    private func resolvedLocale(
        requested: Locale?,
        progress: @escaping @Sendable (Double, String) async -> Void
    ) async throws -> Locale {
        if useSpeechAnalyzer {
            do {
                return try await analyzerLocale(requested: requested, progress: progress)
            } catch {
                // O provider experimental nunca impede o caminho estável. Se
                // locale ou assets do Analyzer não estiverem prontos, usamos
                // imediatamente o locale equivalente do SFSpeechRecognizer.
                return try legacyLocale(requested: requested)
            }
        }
        return try legacyLocale(requested: requested)
    }

    private func legacyLocale(requested: Locale?) throws -> Locale {
        let supported = Array(SFSpeechRecognizer.supportedLocales())
        let candidate = requested ?? SpeechLocalePolicy.preferredAutomaticLocale(
            deviceLocale: .autoupdatingCurrent,
            supportedLocales: supported
        )
        if let exact = supported.first(where: {
            $0.identifier(.bcp47).caseInsensitiveCompare(candidate.identifier(.bcp47)) == .orderedSame
        }) {
            return exact
        }
        let language = candidate.identifier(.bcp47).split(separator: "-").first
        guard let equivalent = supported.first(where: {
            $0.identifier(.bcp47).split(separator: "-").first == language
        }) else {
            throw TranscriptionError.unsupportedLocale(candidate)
        }
        return equivalent
    }

    private func analyzerLocale(
        requested: Locale?,
        progress: @escaping @Sendable (Double, String) async -> Void
    ) async throws -> Locale {
        let automaticLocale = await SpeechLocalePolicy.automaticLocale()
        let requested = requested ?? automaticLocale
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
            await progress(0, "Preparando recursos locais do idioma")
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

nonisolated enum SpeechLocalePolicy {
    static func preferredAutomaticLocale(
        deviceLocale: Locale,
        supportedLocales: [Locale]
    ) -> Locale {
        let deviceIdentifier = deviceLocale.identifier(.bcp47)
        if let exact = supportedLocales.first(where: {
            $0.identifier(.bcp47).caseInsensitiveCompare(deviceIdentifier) == .orderedSame
        }) {
            return exact
        }
        let deviceLanguage = deviceIdentifier.split(separator: "-").first?.lowercased()
        if let sameLanguage = supportedLocales.first(where: {
            $0.identifier(.bcp47).split(separator: "-").first?.lowercased() == deviceLanguage
        }) {
            return sameLanguage
        }
        return Locale(identifier: "pt-BR")
    }

    static func automaticLocale() async -> Locale {
        preferredAutomaticLocale(
            deviceLocale: .autoupdatingCurrent,
            supportedLocales: await SpeechTranscriber.supportedLocales
        )
    }
}

actor FallbackSpeechChunkRecognizer: SpeechChunkRecognizing {
    private let primary: any SpeechChunkRecognizing
    private let fallback: any SpeechChunkRecognizing

    init(primary: any SpeechChunkRecognizing, fallback: any SpeechChunkRecognizing) {
        self.primary = primary
        self.fallback = fallback
    }

    func recognize(
        audioURL: URL,
        locale: Locale,
        timeout: TimeInterval,
        progress: @escaping @Sendable (TimeInterval, RecognizedAudioChunk?) async -> Void
    ) async throws -> RecognizedAudioChunk {
        do {
            let result = try await primary.recognize(
                audioURL: audioURL,
                locale: locale,
                timeout: timeout,
                progress: progress
            )
            guard !result.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return try await fallback.recognize(
                    audioURL: audioURL,
                    locale: locale,
                    timeout: timeout,
                    progress: progress
                )
            }
            return result
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return try await fallback.recognize(
                audioURL: audioURL,
                locale: locale,
                timeout: timeout,
                progress: progress
            )
        }
    }
}

actor SpeechAnalyzerChunkRecognizer: SpeechChunkRecognizing {
    func recognize(
        audioURL: URL,
        locale: Locale,
        timeout: TimeInterval,
        progress: @escaping @Sendable (TimeInterval, RecognizedAudioChunk?) async -> Void
    ) async throws -> RecognizedAudioChunk {
        let transcriber = SpeechTranscriber(
            locale: locale,
            preset: .timeIndexedTranscriptionWithAlternatives
        )
        let analyzer = SpeechAnalyzer(modules: [transcriber])

        let resultsTask = Task {
            var textParts: [String] = []
            var segments: [TranscriptSegmentDraft] = []
            for try await result in transcriber.results where result.isFinal {
                let text = String(result.text.characters)
                let end = result.range.start.seconds + result.range.duration.seconds
                textParts.append(text)
                segments.append(contentsOf: SpeechTimedTextSegmentation.segments(
                    from: result.text, fallbackRange: result.range).map {
                    TranscriptSegmentDraft(startTime: $0.startTime, endTime: $0.endTime,
                        text: $0.text, speakerID: nil, confidence: $0.confidence)
                })
                await progress(
                    end,
                    RecognizedAudioChunk(
                        text: textParts.joined(separator: " "),
                        segments: segments,
                        provider: SpeechRecognitionProviderDescriptor(
                            name: "SpeechAnalyzer on-device",
                            version: "SpeechAnalyzer • iOS \(ProcessInfo.processInfo.operatingSystemVersionString)"
                        )
                    )
                )
            }
            return RecognizedAudioChunk(
                text: textParts.joined(separator: " "),
                segments: segments,
                provider: SpeechRecognitionProviderDescriptor(
                    name: "SpeechAnalyzer on-device",
                    version: "SpeechAnalyzer • iOS \(ProcessInfo.processInfo.operatingSystemVersionString)"
                )
            )
        }

        do {
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask {
                    let file = try AVAudioFile(forReading: audioURL)
                    if let lastSample = try await analyzer.analyzeSequence(from: file) {
                        try await analyzer.finalizeAndFinish(through: lastSample)
                    } else {
                        await analyzer.cancelAndFinishNow()
                    }
                }
                group.addTask {
                    try await Task.sleep(for: .seconds(timeout))
                    throw TranscriptionError.timedOut
                }
                _ = try await group.next()
                group.cancelAll()
            }
            try Task.checkCancellation()
            return try await resultsTask.value
        } catch {
            resultsTask.cancel()
            await analyzer.cancelAndFinishNow()
            throw error
        }
    }
}

actor AppleSpeechChunkRecognizer: SpeechChunkRecognizing {
    func recognize(
        audioURL: URL,
        locale: Locale,
        timeout: TimeInterval,
        progress: @escaping @Sendable (TimeInterval, RecognizedAudioChunk?) async -> Void
    ) async throws -> RecognizedAudioChunk {
        guard let recognizer = SFSpeechRecognizer(locale: locale),
              recognizer.isAvailable,
              recognizer.supportsOnDeviceRecognition else {
            throw TranscriptionError.unavailable
        }
        let request = SFSpeechURLRecognitionRequest(url: audioURL)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true

        let box = RecognitionTaskBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                box.install(continuation: continuation)
                let task = recognizer.recognitionTask(with: request) { result, error in
                    if let error {
                        box.finish(.failure(error))
                    } else if let result {
                        let transcription = result.bestTranscription
                        let elapsed = transcription.segments.last.map {
                            $0.timestamp + $0.duration
                        } ?? 0
                        let segments = transcription.segments.map { segment in
                            TranscriptSegmentDraft(
                                startTime: segment.timestamp,
                                endTime: segment.timestamp + segment.duration,
                                text: segment.substring,
                                speakerID: nil,
                                confidence: Double(segment.confidence)
                            )
                        }
                        let recognized = RecognizedAudioChunk(
                            text: transcription.formattedString,
                            segments: segments,
                            provider: SpeechRecognitionProviderDescriptor(
                                name: "SFSpeechRecognizer on-device",
                                version: Self.runtimeVersion
                            )
                        )
                        Task { await progress(elapsed, recognized) }
                        guard result.isFinal else { return }
                        box.finish(
                            .success(recognized)
                        )
                    }
                }
                box.install(task: task)
                box.startTimeout(after: timeout)
            }
        } onCancel: {
            box.cancel()
        }
    }

    nonisolated private static var runtimeVersion: String {
        "SFSpeechRecognizer • iOS \(ProcessInfo.processInfo.operatingSystemVersionString)"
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
