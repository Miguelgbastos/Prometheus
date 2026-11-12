import AVFAudio
import Foundation
import Observation
import UIKit

enum PlaybackTimeline {
    nonisolated static func clampedPosition(_ position: TimeInterval, duration: TimeInterval) -> TimeInterval {
        min(max(0, position), max(0, duration))
    }

    nonisolated static func remaining(position: TimeInterval, duration: TimeInterval) -> TimeInterval {
        max(0, duration - clampedPosition(position, duration: duration))
    }
}

/// O novo core só é ativado explicitamente em builds de diagnóstico até a
/// validação física provar que o tap recebe áudio real neste aparelho.
nonisolated enum CaptureBackend: Equatable, Sendable {
    case m4aRecorder
    case audioEngineSegments

    static func fromLaunchArguments(
        _ arguments: [String] = ProcessInfo.processInfo.arguments
    ) -> CaptureBackend {
        arguments.contains("-audioEngineCapture") ? .audioEngineSegments : .m4aRecorder
    }
}

@MainActor
@Observable
final class RecordingEngine: NSObject {
    enum EngineState: Equatable {
        case idle, requestingPermission, recording, paused, interrupted, failed(String)

        /// Recuperação pertence a uma sessão nova/com falha, nunca à captura
        /// viva. O SwiftUI pode recriar RecordView durante uma interrupção.
        var allowsLaunchRecovery: Bool {
            switch self {
            case .idle, .failed: true
            case .requestingPermission, .recording, .paused, .interrupted: false
            }
        }
    }

    private(set) var state: EngineState = .idle
    private(set) var elapsed: TimeInterval = 0
    private(set) var lastError: String?
    private(set) var statusNotice: String?
    /// Incrementado por uma ação vinda da Live Activity. A tela de gravação
    /// observa esse valor e executa o mesmo fluxo seguro de parar e salvar
    /// usado pelo botão principal.
    private(set) var liveActivityStopRequest = 0
    /// Valor normalizado entre 0 e 1 para uma indicação visual simples.
    private(set) var inputLevel: Float = 0
    private(set) var recoverableDraft: RecordingDraft?
    private var recorder: M4AContinuationRecorder?
    private var segmentedCapture: AudioEngineSegmentedCapture?
    private var recordingURL: URL?
    private var recordingStartedAt: Date?
    private var recordingSessionID: UUID?
    private var timer: Timer?
    private var isStopping = false
    private var lastJournalCheckpointElapsed: TimeInterval = 0
    /// A capacidade `audio` mantém a captura viva em segundo plano. Esta tarefa
    /// complementar dá tempo para preservar o manifesto caso o sistema venha a
    /// suspender o processo enquanto a gravação ainda está ativa.
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    private let audioSession = AudioSessionManager()
    private let interruptionController = AudioSessionInterruptionController()
    private let liveActivity = RecordingLiveActivityController()
    private let captureBenchmark = CaptureBenchmarkRecorder()
    private let benchmarkResources = ResourceMonitor()
    private let captureBackend: CaptureBackend
    private let captureConfiguration: RecordingConfiguration

    init(configuration: RecordingConfiguration = .default) {
        // A configuração segmentada permanece no domínio para uma futura
        // captura longa. No aparelho atual, AVAudioRecorder é o caminho
        // principal porque o tap de AVAudioEngine produz amostras zeradas.
        self.captureBackend = CaptureBackend.fromLaunchArguments()
        self.captureConfiguration = configuration
        super.init()
        RecordingLiveActivityActions.installStopRecordingHandler { [weak self] in
            self?.requestStopFromLiveActivity()
        }
        RecordingAppIntentActions.installStartRecordingHandler { [weak self] in
            await self?.start()
        }
        RecordingAppIntentActions.installControls(RecordingIntentControls(
            state: { [weak self] in self?.state },
            isFinalizing: { [weak self] in self?.isStopping ?? false },
            pause: { [weak self] in self?.pause() },
            resume: { [weak self] in self?.resume() }
        ))
        interruptionController.onEvent = { [weak self] event in self?.handleSessionEvent(event) }
        interruptionController.start()
    }

    var isCapturing: Bool {
        state == .recording || state == .paused || state == .interrupted
    }
    var isFinalizing: Bool { isStopping }

    func requestPermission() async -> Bool {
        state = .requestingPermission
        let granted = await AVAudioApplication.requestRecordPermission()
        guard granted else {
            fail("O microfone está desativado para o Prometheus. Ative-o em Ajustes > Privacidade e Segurança > Microfone.")
            return false
        }
        state = .idle
        return true
    }

    func start() async {
        guard case .idle = state else { return }
        guard RecordingRecoveryPolicy.allowsNewCapture(
            hasRecoverableDraft: recoverableDraft != nil
        ) else {
            statusNotice = "Salve ou descarte a gravação recuperada antes de iniciar outra."
            return
        }
        guard await requestPermission() else { return }

        do {
            isStopping = false
            guard RecordingStoragePolicy.canStart(availableBytes: RecordingFileManager.availableSpace()) else {
                throw RecordingError.insufficientStorage(requiredBytes: RecordingStoragePolicy.minimumAvailableBytes)
            }
            try audioSession.activateForRecording()
            let startedAt = Date.now
            let sessionID = UUID()
            let url: URL
            // Uma tarefa pendente jamais deve ganhar prioridade sobre a nova
            // captura. O diário será criado em seguida, antes do gravador
            // começar a aceitar amostras.
            TranscriptionBackgroundTaskManager.shared.suspendAutomaticProcessingForActiveCapture()
            switch captureBackend {
            case .m4aRecorder:
                url = try RecordingFileManager.makeImmutableAudioURL().appendingPathExtension("parts")
                let recorder = try M4AContinuationRecorder(directory: url, sessionID: sessionID, createdAt: startedAt, delegate: self)
                try RecordingRecoveryManager.saveJournal(for: url, createdAt: startedAt, sessionID: sessionID, phase: .recording, elapsed: 0, lifecycleEvent: "recordingStarted")
                try recorder.record()
                self.recorder = recorder
            case .audioEngineSegments:
                url = try RecordingFileManager.makeSessionDirectory(sessionID: sessionID)
                try RecordingRecoveryManager.saveJournal(for: url, createdAt: startedAt, sessionID: sessionID, phase: .recording, elapsed: 0, lifecycleEvent: "audioEngineCaptureStarted")
                let capture = AudioEngineSegmentedCapture(configuration: captureConfiguration)
                try capture.start(sessionID: sessionID, directory: url)
                segmentedCapture = capture
            }
            recordingURL = url
            recordingStartedAt = startedAt
            recordingSessionID = sessionID
            elapsed = 0
            inputLevel = 0
            lastJournalCheckpointElapsed = 0
            statusNotice = nil
            state = .recording
            captureBenchmark.start(
                sessionID: UUID(),
                capture: .init(
                    format: "AAC in MPEG-4 (.m4a)",
                    sampleRate: 44_100,
                    channelCount: 1,
                    bitRate: 64_000
                ),
                resources: benchmarkResources,
                route: .current()
            )
            beginBackgroundProtectionIfNeeded()
            startTimer()
            liveActivity.begin(sessionID: sessionID)
        } catch {
            fail(error.localizedDescription)
        }
    }

    func pause(reason: String = "Pausada manualmente") {
        guard case .recording = state else { return }
        do { try recorder?.pause(reason: reason) }
        catch { lastError = error.localizedDescription }
        segmentedCapture?.pause()
        let captureElapsed = currentCaptureElapsed
        elapsed = max(elapsed, captureElapsed)
        state = .paused
        inputLevel = 0
        timer?.invalidate()
        captureBenchmark.recordInterruption(reason, route: .current())
        captureBenchmark.record(
            recordedDuration: captureElapsed,
            resources: benchmarkResources,
            route: .current(),
            force: true
        )
        RecordingRecoveryManager.checkpoint(
            phase: .paused,
            elapsed: captureElapsed,
            lifecycleEvent: reason
        )
        liveActivity.pause(elapsed: captureElapsed)
    }

    func resume() {
        guard !isStopping, state == .paused || state == .interrupted else { return }
        do {
            try audioSession.activateForRecording()
        } catch {
            statusNotice = "Ainda não foi possível reativar o microfone. A mesma sessão permanece pausada; tente Retomar novamente."
            lastError = error.localizedDescription
            return
        }
        do {
            guard recorder != nil || segmentedCapture != nil else { throw RecordingError.couldNotStart }
            try recorder?.record()
            try segmentedCapture?.resume()
        } catch {
            statusNotice = "Não foi possível retomar agora. Os trechos anteriores foram preservados; tente novamente ou pare e salve."
            lastError = error.localizedDescription
            return
        }
        state = .recording
        statusNotice = nil
        lastError = nil
        RecordingRecoveryManager.checkpoint(
            phase: .recording,
            elapsed: currentCaptureElapsed,
            lifecycleEvent: "recordingResumed"
        )
        captureBenchmark.recordInterruption("Retomada da gravação", route: .current())
        beginBackgroundProtectionIfNeeded()
        startTimer()
        liveActivity.updateRecording(elapsed: currentCaptureElapsed)
    }

    func stop() async -> RecordingDraft? {
        guard !isStopping, var url = recordingURL else { return nil }
        isStopping = true
        defer { isStopping = false }
        let duration: TimeInterval
        if let recorder {
            do {
                timer?.invalidate()
                let completed = try await recorder.finish()
                url = completed.url
                duration = completed.duration
                try RecordingRecoveryManager.saveJournal(for: url, createdAt: recordingStartedAt ?? .now,
                    sessionID: recordingSessionID, phase: .paused, elapsed: duration, lifecycleEvent: "partsAssembled",
                    timeZoneIdentifier: RecordingRecoveryManager.captureTimeZoneIdentifier)
            } catch {
                CaptureFailureDiagnostics.record(.finalization, sessionID: recordingSessionID, error: error)
                state = .interrupted
                statusNotice = "Os trechos estão preservados. Não foi possível finalizar o áudio; tente Parar e salvar novamente."
                lastError = error.localizedDescription
                liveActivity.interrupt(elapsed: currentCaptureElapsed)
                return nil
            }
        } else if let segmentedCapture {
            do {
                let completed = try await segmentedCapture.stop()
                duration = completed.timeline.duration
            } catch {
                CaptureFailureDiagnostics.record(.finalization, sessionID: recordingSessionID, error: error)
                state = .interrupted
                statusNotice = "Os trechos estão preservados. Não foi possível finalizar o áudio; tente Parar e salvar novamente."
                lastError = error.localizedDescription
                liveActivity.interrupt(elapsed: currentCaptureElapsed)
                return nil
            }
        } else {
            return nil
        }
        do {
            try captureBenchmark.finish(
                recordingURL: url,
                duration: duration,
                resources: benchmarkResources,
                route: .current()
            )
        } catch {
            // O áudio é a prioridade. Falha ao salvar telemetria de benchmark
            // nunca invalida uma gravação real.
        }
        timer?.invalidate()
        self.recorder = nil
        segmentedCapture = nil
        recordingURL = nil
        let startedAt = recordingStartedAt ?? .now
        recordingStartedAt = nil
        let sessionID = recordingSessionID ?? UUID()
        recordingSessionID = nil
        state = .idle
        let timeline = (try? RecordingRecoveryManager.recoverSession(at: url, sessionID: sessionID).timeline)
        let draft = RecordingDraft(url: url, duration: duration, createdAt: startedAt, timeline: timeline, sessionID: sessionID,
            timeZoneIdentifier: RecordingRecoveryManager.captureTimeZoneIdentifier)
        preserveUnsavedDraft(draft)
        elapsed = 0
        inputLevel = 0
        audioSession.deactivateAfterRecording()
        endBackgroundProtection()
        liveActivity.finish(elapsed: duration)
        return draft
    }

    private func requestStopFromLiveActivity() {
        guard state == .recording || state == .paused || state == .interrupted else { return }
        liveActivityStopRequest &+= 1
    }

    func recoverAfterLaunch() {
        // Não varrer/finalizar arquivos ainda usados por este processo nem
        // transformar uma captura interrompida em ociosa/nova.
        guard state.allowsLaunchRecovery, !isStopping else { return }
        if recoverableDraft == nil {
            recoverableDraft = RecordingRecoveryManager.recoverableDraft()
        }
        // Um processo novo não pode se reconectar com segurança a um
        // AVAudioRecorder anterior. A atividade antiga deve ser encerrada e o
        // áudio fechado é oferecido como um rascunho único para salvar.
        if state == .idle {
            liveActivity.reconcileOrphanedActivities()
        }
    }

    func markSaved(_ draft: RecordingDraft) {
        RecordingRecoveryManager.clearJournal(matching: draft.url)
        recoverableDraft = nil
    }

    /// O fim da captura não significa que o índice SwiftData já foi salvo.
    /// Mantém a mesma sessão disponível para tentar salvar de novo e bloqueia
    /// outro início mesmo se a tela for recriada durante essa etapa.
    func preserveUnsavedDraft(_ draft: RecordingDraft) {
        recoverableDraft = draft
    }

    func prepareRecoveredDraft(_ draft: RecordingDraft) async throws -> RecordingDraft {
        guard !isStopping else { throw RecordingError.couldNotStart }
        isStopping = true
        defer { isStopping = false }
        guard M4AContinuationManifest.contains(draft.url) else { return draft }
        let completed = try await M4AContinuationAssembly.assemble(draft.url)
        try RecordingRecoveryManager.saveJournal(for: completed.url, createdAt: draft.createdAt,
            sessionID: draft.sessionID, phase: .paused, elapsed: completed.duration, lifecycleEvent: "partsRecovered",
            timeZoneIdentifier: draft.timeZoneIdentifier)
        return RecordingDraft(url: completed.url, duration: completed.duration, createdAt: draft.createdAt, sessionID: draft.sessionID,
            timeZoneIdentifier: draft.timeZoneIdentifier)
    }

    func discard(_ draft: RecordingDraft) {
        if draft.url.pathExtension == "m4a" {
            try? FileManager.default.removeItem(at: draft.url.appendingPathExtension("parts"))
        }
        try? FileManager.default.removeItem(at: draft.url)
        RecordingRecoveryManager.clearJournal(matching: draft.url)
        recoverableDraft = nil
    }

    /// Ir para a tela inicial ou bloquear o aparelho não é uma pausa. O modo
    /// `audio` declarado no app mantém o `AVAudioRecorder` ativo.
    func movedToBackground() {
        guard state == .recording else { return }
        beginBackgroundProtectionIfNeeded()
        statusNotice = "Gravando em segundo plano neste iPhone."
        captureBenchmark.recordEvent("enteredBackground", route: .current())
        RecordingRecoveryManager.checkpoint(
            phase: .recording,
            elapsed: elapsed,
            lifecycleEvent: "enteredBackground"
        )
    }

    func returnedToForeground() {
        guard state == .recording else { return }
        if let recorder, !recorder.isRecording, !isStopping {
            handleSessionEvent(.becameInactive)
            return
        }
        statusNotice = nil
        captureBenchmark.recordEvent("returnedToForeground", route: .current())
        RecordingRecoveryManager.checkpoint(
            phase: .recording,
            elapsed: elapsed,
            lifecycleEvent: "returnedToForeground"
        )
    }

    private func startTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.updateElapsed()
            }
        }
    }

    private func updateElapsed() {
        guard recorder != nil || segmentedCapture != nil else { return }
        guard !isStopping else { return }
        if state == .recording, let recorder, !recorder.isRecording {
            handleSessionEvent(.becameInactive)
            return
        }
        recorder?.updateMeters()
        elapsed = currentCaptureElapsed
        inputLevel = recorder.map { Self.normalizedLevel(fromDecibels: $0.averagePower(forChannel: 0)) }
            ?? segmentedCapture?.inputLevel
            ?? 0
        if elapsed - lastJournalCheckpointElapsed >= 15 {
            lastJournalCheckpointElapsed = elapsed
            RecordingRecoveryManager.checkpoint(
                phase: .recording,
                elapsed: elapsed,
                lifecycleEvent: "checkpoint"
            )
        }
        captureBenchmark.record(
            recordedDuration: elapsed,
            resources: benchmarkResources,
            route: .current()
        )
    }

    private var currentCaptureElapsed: TimeInterval {
        recorder?.currentTime ?? segmentedCapture?.elapsed ?? elapsed
    }

    private func fail(_ message: String) {
        let wasInterrupted = state == .interrupted
        lastError = message
        state = .failed(message)
        captureBenchmark.recordInterruption("Falha: \(message)", route: .current())
        captureBenchmark.discard()
        let phase: RecordingRecoveryManager.CapturePhase = wasInterrupted ? .interrupted : .paused
        RecordingRecoveryManager.checkpoint(
            phase: phase,
            elapsed: elapsed,
            lifecycleEvent: "failure"
        )
        endBackgroundProtection()
        liveActivity.finish(elapsed: elapsed)
    }

    private func beginBackgroundProtectionIfNeeded() {
        guard backgroundTaskID == .invalid else { return }
        backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "PrometheusRecording") { [weak self] in
            Task { @MainActor in
                // A expiração não deve parar uma sessão de áudio que o sistema
                // ainda permite. Ela somente encerra a proteção adicional.
                self?.endBackgroundProtection()
            }
        }
    }

    private func endBackgroundProtection() {
        guard backgroundTaskID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTaskID)
        backgroundTaskID = .invalid
    }

    nonisolated private static func normalizedLevel(fromDecibels decibels: Float) -> Float {
        // AVAudioRecorder mede potência em dB. -60 dB é silêncio visual; a
        // curva torna vozes em volume normal perceptíveis no medidor.
        let clamped = max(-60, min(0, decibels))
        return sqrt(pow(10, clamped / 20))
    }

    private func handleSessionEvent(_ event: AudioSessionInterruptionController.Event) {
        switch event {
        case .becameInactive:
            guard case .recording = state else { return }
            pause(reason: "Pausada por interrupção do sistema")
            state = .interrupted
            statusNotice = "A gravação foi pausada por uma interrupção. Toque em Retomar quando estiver pronto."
            RecordingRecoveryManager.checkpoint(
                phase: .interrupted,
                elapsed: elapsed,
                lifecycleEvent: "systemInterruption"
            )
            liveActivity.interrupt(elapsed: elapsed)
        case .resumeRecommended:
            guard case .interrupted = state else { return }
            statusNotice = "O sistema permite retomar. Revise o microfone e toque em Retomar."
        case .doNotResume:
            guard case .interrupted = state else { return }
            statusNotice = "O sistema não recomenda retomar ainda. A gravação permanece preservada."
        case .routeChanged(let reason, let inputWasRemoved, let inputIsAvailable):
            guard state == .recording || state == .paused || state == .interrupted else { return }
            captureBenchmark.recordEvent("routeChanged: \(reason)", route: .current())
            switch AudioRouteRecoveryPolicy.decision(
                inputWasRemoved: inputWasRemoved,
                inputIsAvailable: inputIsAvailable
            ) {
            case .continueRecording where inputWasRemoved:
                captureBenchmark.recordInterruption("Rota de entrada removida", route: .current())
                statusNotice = "O dispositivo de áudio foi removido. A gravação continua usando a rota disponível."
            case .pauseAndAwaitInput:
                guard case .recording = state else { return }
                pause(reason: "Pausada porque não há entrada de áudio disponível")
                state = .interrupted
                statusNotice = "A entrada de áudio foi removida. Conecte ou selecione um microfone e toque em Retomar."
                RecordingRecoveryManager.checkpoint(
                    phase: .interrupted,
                    elapsed: elapsed,
                    lifecycleEvent: "inputUnavailable"
                )
                liveActivity.interrupt(elapsed: elapsed)
            case .continueRecording:
                break
            }
        case .mediaServicesReset:
            guard case .recording = state else { return }
            pause(reason: "Pausada após reinício dos serviços de áudio")
            state = .interrupted
            statusNotice = "Os serviços de áudio foram reiniciados. Toque em Retomar para configurar a sessão novamente."
            RecordingRecoveryManager.checkpoint(
                phase: .interrupted,
                elapsed: elapsed,
                lifecycleEvent: "mediaServicesReset"
            )
            liveActivity.interrupt(elapsed: elapsed)
        }
    }

}

extension RecordingEngine: AVAudioRecorderDelegate {
    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        let identity = ObjectIdentifier(recorder)
        Task { @MainActor [weak self] in
            guard let self, !self.isStopping, self.state == .recording,
                  self.recorder?.activeRecorderID == identity else { return }
            self.handleSessionEvent(.becameInactive)
            self.statusNotice = "O sistema interrompeu o microfone. A mesma reunião e os trechos anteriores foram preservados; toque em Retomar."
        }
    }
    nonisolated func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: Error?) {
        guard let error else { return }
        let identity = ObjectIdentifier(recorder)
        Task { @MainActor [weak self] in
            guard let self, self.recorder?.activeRecorderID == identity else { return }
            self.pause(reason: "Falha do encoder")
            self.state = .interrupted
            self.statusNotice = "O microfone foi interrompido. Os trechos anteriores estão preservados; toque em Retomar."
            self.lastError = error.localizedDescription
        }
    }
}

@MainActor
@Observable
final class AudioPlaybackEngine: NSObject {
    enum PlaybackState: Equatable { case idle, playing, paused, failed(String) }

    private(set) var state: PlaybackState = .idle
    private(set) var elapsed: TimeInterval = 0
    private var player: AVAudioPlayer?
    private var timer: Timer?
    private var preparedAudio: SegmentedAudioMaterializer.PreparedAudio?
    private var sourceURL: URL?
    private var ownsAudioSession = false

    func toggle(audio: AudioAssetDescriptor) {
        switch state {
        case .playing:
            pause()
        case .paused:
            play(audio: audio, from: elapsed)
        case .idle, .failed:
            play(audio: audio, from: 0)
        }
    }

    func play(audio: AudioAssetDescriptor, from time: TimeInterval = 0) {
        do {
            try preparePlayer(for: audio)
            let duration = player?.duration ?? audio.duration
            let position = PlaybackTimeline.clampedPosition(time, duration: duration)
            player?.currentTime = position
            guard player?.play() == true else { throw RecordingError.couldNotStart }
            elapsed = player?.currentTime ?? position
            state = .playing
            startTimer()
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    /// Move o cabeçote sem iniciar a reprodução. Isso permite que o usuário
    /// ajuste a posição antes de tocar em Play, como no Gravador do iPhone.
    func seek(to time: TimeInterval, audio: AudioAssetDescriptor) {
        do {
            try preparePlayer(for: audio)
            let duration = player?.duration ?? audio.duration
            let position = PlaybackTimeline.clampedPosition(time, duration: duration)
            player?.currentTime = position
            elapsed = position
            if case .idle = state { state = .paused }
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    func skip(by interval: TimeInterval, audio: AudioAssetDescriptor) {
        seek(to: elapsed + interval, audio: audio)
    }

    func stop() {
        // Fechar um detalhe sem player não é uma operação de áudio. E uma
        // captura que assumiu a sessão tem precedência sobre o player antigo.
        let releaseSession = PlaybackSessionReleasePolicy.shouldRelease(
            ownsPlayer: ownsAudioSession, captureActive: RecordingRecoveryManager.hasActiveCapture)
        ownsAudioSession = false
        player?.stop()
        player = nil
        if let preparedAudio { SegmentedAudioMaterializer.removeIfNeeded(preparedAudio) }
        preparedAudio = nil
        sourceURL = nil
        if releaseSession {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        timer?.invalidate()
        elapsed = 0
        state = .idle
    }

    private func preparePlayer(for audio: AudioAssetDescriptor) throws {
        guard sourceURL != audio.url || player == nil else { return }
        stop()
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .default)
        try session.setActive(true)
        ownsAudioSession = true
        let prepared = try SegmentedAudioMaterializer.prepare(audio)
        preparedAudio = prepared
        sourceURL = audio.url
        player = try AVAudioPlayer(contentsOf: prepared.url)
        player?.delegate = self
        player?.prepareToPlay()
    }

    private func pause() {
        player?.pause()
        timer?.invalidate()
        elapsed = player?.currentTime ?? elapsed
        state = .paused
    }

    private func startTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.elapsed = self?.player?.currentTime ?? 0
            }
        }
    }
}

extension AudioPlaybackEngine: AVAudioPlayerDelegate {
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in self?.stop() }
    }
}
