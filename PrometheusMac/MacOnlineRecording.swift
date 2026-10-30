import AVFoundation
import ScreenCaptureKit

nonisolated enum MacCaptureMode: String, Codable, CaseIterable, Sendable {
    case microphone, online
    var title: String { self == .microphone ? "Somente microfone" : "Microfone e áudio do Mac" }
}

nonisolated enum MacOnlineCaptureError: LocalizedError {
    case unavailable, noAudio, writing, permission
    var errorDescription: String? {
        switch self {
        case .unavailable: "A captura de áudio do Mac não está disponível. Confira as permissões de captura nos Ajustes do Sistema."
        case .noAudio: "Não recebemos áudio do microfone. Os arquivos locais foram preservados para recuperação."
        case .writing: "Não foi possível finalizar o áudio da reunião online. As fontes locais foram preservadas."
        case .permission: "Autorize o Prometheus em Ajustes do Sistema › Privacidade e Segurança › Gravação de Tela e Áudio do Sistema e tente novamente."
        }
    }
}

/// Uma única linha do tempo para as duas fontes. Tempos são do relógio host,
/// nunca da contagem de callbacks (microfone e saída podem ter taxas diferentes).
nonisolated struct MacOnlineTimeline {
    private(set) var origin: Double?
    private(set) var pausedAt: Double?
    private(set) var removed: Double = 0
    private(set) var stopped = false
    private var resumeBoundary: Double = 0
    mutating func resume(at now: Double) {
        guard !stopped else { return }
        if origin == nil { origin = now }
        resumeBoundary = now
        if let pausedAt { removed += max(0, now - pausedAt); self.pausedAt = nil }
    }
    mutating func pause(at now: Double) { if origin != nil && pausedAt == nil { pausedAt = now } }
    mutating func stop() { stopped = true }
    func position(at host: Double) -> Double? {
        guard !stopped, pausedAt == nil, let origin, host.isFinite, host >= resumeBoundary else { return nil }
        let value = host - origin - removed
        return value >= 0 ? value : nil
    }
}

/// All mutable writer state is confined to queue. No samples leave this queue.
nonisolated final class MacOnlineAudioSink: NSObject, SCStreamOutput, @unchecked Sendable {
    let queue = DispatchQueue(label: "Prometheus.onlineAudio", qos: .userInitiated)
    private let writer: AVAssetWriter
    private let systemInput: AVAssetWriterInput
    private let micInput: AVAssetWriterInput
    private let systemReceiver: AVAssetWriterInput.SampleBufferReceiver
    private let micReceiver: AVAssetWriterInput.SampleBufferReceiver
    private var timeline = MacOnlineTimeline()
    private var failure: (any Error)?
    private var frames: [SCStreamOutputType: Int] = [:]
    private var elapsed: Double = 0
    private var ending = false
    private var powers: [SCStreamOutputType: Float] = [:]
    init(url: URL) throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 96_000]
        let systemInput = AVAssetWriterInput(mediaType: .audio, outputSettings: settings)
        let micInput = AVAssetWriterInput(mediaType: .audio, outputSettings: settings)
        for (input, name) in [(systemInput, "Aplicativo"), (micInput, "Microfone")] {
            let label = AVMutableMetadataItem()
            label.identifier = .commonIdentifierTitle; label.value = name as NSString
            input.metadata = [label]
            guard writer.canAdd(input) else { throw MacOnlineCaptureError.writing }
        }
        self.writer = writer; self.systemInput = systemInput; self.micInput = micInput
        systemReceiver = writer.inputReceiver(for: systemInput)
        micReceiver = writer.inputReceiver(for: micInput)
        super.init()
        writer.movieFragmentInterval = CMTime(seconds: 5, preferredTimescale: 48_000)
        try writer.start()
        writer.startSession(atSourceTime: .zero)
    }
    func resume(at host: Double) -> Bool {
        queue.sync { guard !ending, failure == nil else { return false }; timeline.resume(at: host); return true }
    }
    func pause(at host: Double) { queue.sync { timeline.pause(at: host) } }
    func stop() { queue.sync { timeline.stop() } }
    func snapshot() -> (elapsed: Double, healthy: Bool) {
        queue.sync { (elapsed, failure == nil && !ending) }
    }
    func power() -> Float { queue.sync { powers.values.max() ?? -160 } }
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        append(sampleBuffer, type: type)
    }
    /// Internal so the harness can exercise the real writer without capturing anyone.
    func append(_ sample: CMSampleBuffer, type: SCStreamOutputType) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard type == .audio || type == .microphone, !ending, failure == nil,
              CMSampleBufferDataIsReady(sample), CMSampleBufferIsValid(sample),
              let position = timeline.position(at: sample.presentationTimeStamp.seconds) else { return }
        let receiver = type == .audio ? systemReceiver : micReceiver
        var count = 0
        var status = CMSampleBufferGetSampleTimingInfoArray(sample, entryCount: 0, arrayToFill: nil, entriesNeededOut: &count)
        guard status == noErr, count > 0 else { failure = MacOnlineCaptureError.writing; return }
        var timing = [CMSampleTimingInfo](repeating: .init(), count: count)
        status = CMSampleBufferGetSampleTimingInfoArray(sample, entryCount: count, arrayToFill: &timing, entriesNeededOut: &count)
        let offset = sample.presentationTimeStamp - CMTime(seconds: position, preferredTimescale: 1_000_000_000)
        for index in timing.indices {
            timing[index].presentationTimeStamp = timing[index].presentationTimeStamp - offset
            if timing[index].decodeTimeStamp.isValid { timing[index].decodeTimeStamp = timing[index].decodeTimeStamp - offset }
        }
        var adjusted: CMSampleBuffer?
        guard status == noErr,
              CMSampleBufferCreateCopyWithNewTiming(allocator: kCFAllocatorDefault, sampleBuffer: sample,
                sampleTimingEntryCount: timing.count, sampleTimingArray: &timing, sampleBufferOut: &adjusted) == noErr,
              let adjusted else { failure = MacOnlineCaptureError.writing; return }
        // Ponte CF → valor Swift: esta cópia pronta tem timing próprio e
        // nunca será mutada. A fila serial retém apenas leituras da fonte.
        nonisolated(unsafe) let readyCopy = adjusted
        do {
            // A cópia já está pronta; appendImmediately mantém o callback
            // serial e avisa sobre backpressure, sem descartar amostras calado.
            guard try receiver.appendImmediately(CMReadySampleBuffer(unsafeBuffer: readyCopy)) else {
                failure = MacOnlineCaptureError.writing; return
            }
        } catch { failure = error; return }
        frames[type, default: 0] += sample.numSamples
        if let description = sample.formatDescription {
            if let basic = CMAudioFormatDescriptionGetStreamBasicDescription(description),
               let format = AVAudioFormat(streamDescription: basic),
               let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(sample.numSamples)) {
                pcm.frameLength = AVAudioFrameCount(sample.numSamples)
                if CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0,
                    frameCount: Int32(sample.numSamples), into: pcm.mutableAudioBufferList) == noErr,
                   let channel = pcm.floatChannelData?[0] {
                    var square: Double = 0
                    for index in 0..<Int(pcm.frameLength) { square += Double(channel[index]) * Double(channel[index]) }
                    powers[type] = Float(10 * log10(max(1e-16, square / Double(max(1, pcm.frameLength)))))
                }
            }
        }
        elapsed = max(elapsed, position + max(0, sample.duration.seconds.isFinite ? sample.duration.seconds : 0))
    }
    func finish() async throws {
        let alreadyDone: Bool = try queue.sync {
            if writer.status == .completed { return true }
            if let failure { throw failure }
            guard !ending else { throw MacOnlineCaptureError.writing }
            ending = true; timeline.stop()
            systemReceiver.finish(); micReceiver.finish()
            return false
        }
        if !alreadyDone { await writer.finishWriting() }
        guard writer.status == .completed else { throw writer.error ?? MacOnlineCaptureError.writing }
        let complete = queue.sync { frames[.microphone, default: 0] > 0 }
        guard complete else { throw MacOnlineCaptureError.noAudio }
    }
}

@MainActor final class MacOnlineRecorder: NSObject, MacFinalizingCaptureDevice, SCStreamDelegate {
    private let sink: MacOnlineAudioSink
    private var stream: SCStream?
    private var active = false
    private var expectedStop = false
    var onUnexpectedStop: (() -> Void)?
    var currentTime: TimeInterval { sink.snapshot().elapsed }
    var isRecording: Bool { active && sink.snapshot().healthy }
    init(sourceURL: URL) throws { sink = try MacOnlineAudioSink(url: sourceURL); super.init() }
    func prepare() async throws {
        let content: SCShareableContent
        do { content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false) }
        catch { throw MacOnlineCaptureError.permission }
        guard let display = content.displays.first else { throw MacOnlineCaptureError.unavailable }
        let ownApp = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        let filter = SCContentFilter(display: display, excludingApplications: ownApp, exceptingWindows: [])
        let configuration = SCStreamConfiguration()
        configuration.capturesAudio = true
        configuration.captureMicrophone = true
        configuration.excludesCurrentProcessAudio = true
        configuration.sampleRate = 48_000; configuration.channelCount = 1
        // No .screen output, no video samples or images are stored.
        configuration.width = 2; configuration.height = 2
        configuration.minimumFrameInterval = CMTime(seconds: 1, preferredTimescale: 1)
        let next = SCStream(filter: filter, configuration: configuration, delegate: self)
        try next.addStreamOutput(sink, type: .audio, sampleHandlerQueue: sink.queue)
        try next.addStreamOutput(sink, type: .microphone, sampleHandlerQueue: sink.queue)
        stream = next
        do { try await next.startCapture() }
        catch { try? await next.stopCapture(); stream = nil; throw error }
    }
    func record() -> Bool {
        guard stream != nil, !expectedStop else { return false }
        active = sink.resume(at: CMClockGetTime(CMClockGetHostTimeClock()).seconds)
        return active
    }
    func pause() { sink.pause(at: CMClockGetTime(CMClockGetHostTimeClock()).seconds); active = false }
    func stop() { expectedStop = true; active = false; sink.stop() }
    func power() -> Float { sink.power() }
    func finishCapture() async throws {
        expectedStop = true; active = false
        if let stream { try? await stream.stopCapture(); self.stream = nil }
        try await sink.finish()
    }
    nonisolated func stream(_ stream: SCStream, didStopWithError error: any Error) {
        Task { @MainActor [weak self] in
            guard let self, !self.expectedStop else { return }
            self.active = false; self.onUnexpectedStop?()
        }
    }
}

/// The immutable MOV keeps both source tracks locally. Only the closed AAC
/// listening/transcription copy enters the existing one-audio CloudKit contract.
enum MacOnlineAudioMaterializer {
    static func prepareIfNeeded(in directory: URL) async throws {
        let destination = directory.appendingPathComponent("audio.m4a")
        guard !FileManager.default.fileExists(atPath: destination.path) else { return }
        let source = directory.appendingPathComponent("online-sources.mov")
        guard FileManager.default.fileExists(atPath: source.path) else { return }
        let asset = AVURLAsset(url: source)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard (1...2).contains(tracks.count) else { throw MacOnlineCaptureError.noAudio }
        if tracks.count == 1 {
            // A meeting may contain only local speech. Preserve that recording
            // when the system source emitted no buffers, but never accept only
            // remote audio as a complete microphone recording.
            let metadata = try await tracks[0].load(.metadata)
            var microphone = false
            for item in metadata where item.commonKey == .commonKeyTitle {
                if try await item.load(.stringValue) == "Microfone" { microphone = true }
            }
            guard microphone else { throw MacOnlineCaptureError.noAudio }
        }
        let composition = AVMutableComposition()
        var mixParameters: [AVMutableAudioMixInputParameters] = []
        for track in tracks {
            let range = try await track.load(.timeRange)
            guard range.duration.seconds.isFinite, range.duration.seconds > 0,
                  let target = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                throw MacOnlineCaptureError.noAudio
            }
            try target.insertTimeRange(range, of: track, at: range.start)
            let parameter = AVMutableAudioMixInputParameters(track: target)
            parameter.setVolume(tracks.count == 2 ? 0.5 : 1, at: .zero)
            mixParameters.append(parameter)
        }
        let mix = AVMutableAudioMix(); mix.inputParameters = mixParameters
        guard let exporter = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetAppleM4A) else {
            throw MacOnlineCaptureError.writing
        }
        exporter.audioMix = mix
        let temporary = directory.appendingPathComponent("online-mix-\(UUID()).m4a")
        defer { try? FileManager.default.removeItem(at: temporary) }
        try await exporter.export(to: temporary, as: .m4a)
        let file = try AVAudioFile(forReading: temporary)
        guard file.length > 0 else { throw MacOnlineCaptureError.noAudio }
        try FileManager.default.moveItem(at: temporary, to: destination)
    }
}
