import AppKit
import AVFoundation
import Observation

@MainActor protocol MacCaptureDevice: AnyObject {
    var currentTime: TimeInterval { get }
    var isRecording: Bool { get }
    var onUnexpectedStop: (() -> Void)? { get set }
    func record() -> Bool
    func pause()
    func stop()
    func power() -> Float
}

@MainActor protocol MacFinalizingCaptureDevice: MacCaptureDevice {
    func finishCapture() async throws
}

@MainActor final class MacMicrophoneRecorder: NSObject, MacCaptureDevice, AVAudioRecorderDelegate {
    private let recorder: AVAudioRecorder
    var onUnexpectedStop: (() -> Void)?
    var currentTime: TimeInterval { recorder.currentTime }
    var isRecording: Bool { recorder.isRecording }
    init(url: URL) throws {
        recorder = try AVAudioRecorder(url: url, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100,
            AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 96_000,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue
        ])
        super.init()
        recorder.delegate = self
        recorder.isMeteringEnabled = true
    }
    func record() -> Bool { recorder.record() }
    func pause() { recorder.pause() }
    func stop() { recorder.delegate = nil; recorder.stop() }
    func power() -> Float { recorder.updateMeters(); return recorder.averagePower(forChannel: 0) }
    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        Task { @MainActor [weak self] in self?.onUnexpectedStop?() }
    }
    nonisolated func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: (any Error)?) {
        Task { @MainActor [weak self] in self?.onUnexpectedStop?() }
    }
}

/// Única sessão para todas as janelas. Minimizar/trocar de janela não recria
/// a captura. Pausa mantém o mesmo recorder/arquivo/UUID, sem incluir silêncio.
@MainActor @Observable
final class MacRecordingController {
    enum State: Equatable { case idle, requestingPermission, recording, paused, saving, awaitingSave }
    private(set) var state: State = .idle
    private(set) var elapsed: TimeInterval = 0
    private(set) var level: Double = 0
    private(set) var errorMessage: String?
    private(set) var lastSavedID: UUID?
    var title = ""
    var captureMode: MacCaptureMode
    private(set) var sessionMode: MacCaptureMode = .microphone
    @ObservationIgnored private let onlineFactory: @MainActor (URL) async throws -> any MacFinalizingCaptureDevice
    var libraryMaintenanceActive = false
    var onSaved: ((MacLocalRecording) async -> Void)?
    @ObservationIgnored private let store: MacLocalRecordingStore
    @ObservationIgnored private let permission: @MainActor () async -> Bool
    @ObservationIgnored private let preferredLanguage: @MainActor () -> String
    @ObservationIgnored private let factory: @MainActor (URL) throws -> any MacCaptureDevice
    @ObservationIgnored private var device: (any MacCaptureDevice)?
    @ObservationIgnored private var draft: MacCaptureDraft?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var activity: NSObjectProtocol?
    var hasSession: Bool { state != .idle }

    init(store: MacLocalRecordingStore = MacLocalRecordingStore(),
         captureMode: MacCaptureMode = .online,
         permission: @escaping @MainActor () async -> Bool = {
             switch AVCaptureDevice.authorizationStatus(for: .audio) {
             case .authorized: return true
             case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
             default: return false
             }
         }, factory: @escaping @MainActor (URL) throws -> any MacCaptureDevice = { try MacMicrophoneRecorder(url: $0) },
         onlineFactory: @escaping @MainActor (URL) async throws -> any MacFinalizingCaptureDevice = { url in
             let recorder = try MacOnlineRecorder(sourceURL: url)
             try await recorder.prepare()
             return recorder
         },
         preferredLanguage: @escaping @MainActor () -> String = { UserDefaults.standard.string(forKey: "macCaptureLanguage") ?? "pt-BR" }) {
        self.store = store; self.permission = permission; self.factory = factory; self.onlineFactory = onlineFactory
        self.preferredLanguage = preferredLanguage
        self.captureMode = captureMode
    }

    func start() async {
        guard !libraryMaintenanceActive else {
            errorMessage = "Aguarde a conclusão da restauração da biblioteca antes de gravar."
            return
        }
        guard state == .idle, draft == nil else { return }
        let mode = captureMode
        state = .requestingPermission; errorMessage = nil; lastSavedID = nil
        guard await permission() else { state = .idle; errorMessage = MacCaptureError.microphoneDenied.localizedDescription; return }
        let now = Date()
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let next = MacCaptureDraft(id: UUID(), createdAt: now,
            title: title.isEmpty ? "Reunião de \(now.formatted(date: .abbreviated, time: .shortened))" : String(title.prefix(512)),
            languageIdentifier: preferredLanguage(), timeZoneIdentifier: TimeZone.current.identifier,
            captureMode: mode)
        do {
            let url = try await store.begin(next)
            draft = next
            let capture: any MacCaptureDevice
            if mode == .online {
                capture = try await onlineFactory(url.deletingLastPathComponent().appendingPathComponent("online-sources.mov"))
            } else { capture = try factory(url) }
            device = capture
            sessionMode = mode
            capture.onUnexpectedStop = { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.draft?.id == next.id,
                          self.state == .recording || self.state == .paused else { return }
                    self.errorMessage = "A captura foi interrompida. Salvando o áudio captado."
                    await self.stop()
                }
            }
            guard capture.record() else { throw MacCaptureError.couldNotStart }
            elapsed = 0; level = 0; state = .recording
            activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled],
                reason: "Gravação de reunião solicitada pelo usuário")
            let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in self?.tick() }
            }
            self.timer = timer
            RunLoop.main.add(timer, forMode: .common)
        } catch {
            device?.stop()
            if let finalizing = device as? any MacFinalizingCaptureDevice { try? await finalizing.finishCapture() }
            device = nil
            // Nenhuma captura começou: o diretório de tentativa é conservado,
            // mas não impede tentar novamente com um UUID novo.
            draft = nil; state = .idle; errorMessage = error.localizedDescription
        }
    }

    func pause() {
        guard state == .recording else { return }
        elapsed = device?.currentTime ?? elapsed
        device?.pause(); level = 0; state = .paused
    }

    func resume() {
        guard state == .paused, let device else { return }
        guard device.record() else { errorMessage = MacCaptureError.couldNotStart.localizedDescription; return }
        errorMessage = nil; state = .recording
    }

    @discardableResult func stop() async -> Bool {
        guard state == .recording || state == .paused || state == .awaitingSave, let draft else { return state == .idle }
        state = .saving
        elapsed = device?.currentTime ?? elapsed
        device?.stop(); timer?.invalidate(); timer = nil; level = 0
        if let activity { ProcessInfo.processInfo.endActivity(activity); self.activity = nil }
        do {
            if let finalizing = device as? any MacFinalizingCaptureDevice { try await finalizing.finishCapture() }
            device = nil
            let saved = try await store.finish(draft)
            self.draft = nil; elapsed = saved.envelope.duration
            await onSaved?(saved)
            lastSavedID = saved.envelope.id
            state = .idle; title = ""
            return true
        } catch {
            state = .awaitingSave
            errorMessage = "Não foi possível concluir o salvamento. O áudio foi preservado. Tente salvar novamente."
            return false
        }
    }

    private func tick() {
        guard state == .recording, let device else { return }
        elapsed = device.currentTime
        level = min(1, max(0, pow(10, Double(device.power()) / 20)))
        if !device.isRecording {
            let expectedID = draft?.id
            Task { [weak self] in
                guard let self, self.draft?.id == expectedID else { return }
                await self.stop()
            }
        }
    }
}

/// Quit normal espera o fechamento do áudio. Uma falha cancela o quit para
/// permitir retry; force-quit continua sujeito à recuperação do container M4A.
@MainActor final class MacRecordingAppDelegate: NSObject, NSApplicationDelegate {
    weak var recording: MacRecordingController?
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let recording, recording.hasSession else { return .terminateNow }
        if recording.state == .requestingPermission || recording.state == .saving { return .terminateCancel }
        Task { let saved = await recording.stop(); sender.reply(toApplicationShouldTerminate: saved) }
        return .terminateLater
    }
}
