import AVFoundation
import ScreenCaptureKit
import SwiftUI
import AppKit

@MainActor final class SyntheticOnlineDevice: MacFinalizingCaptureDevice {
    var currentTime: Double = 0.25
    var isRecording = false
    var onUnexpectedStop: (() -> Void)?
    var finishes = 0
    var failFirstFinish = true
    let destination: URL
    init(_ source: URL) { destination = source.deletingLastPathComponent().appendingPathComponent("audio.m4a") }
    func record() -> Bool { isRecording = true; return true }
    func pause() { isRecording = false }
    func stop() { isRecording = false }
    func power() -> Float { -12 }
    func finishCapture() async throws {
        finishes += 1
        if failFirstFinish && finishes == 1 { throw MacOnlineCaptureError.writing }
        if !FileManager.default.fileExists(atPath: destination.path) { try SyntheticCaptureDevice.writeTone(to: destination) }
    }
}

enum MacOnlineCaptureChecks {
    static func run(root: URL) async throws {
        var timeline = MacOnlineTimeline()
        precondition(timeline.position(at: 100) == nil)
        timeline.resume(at: 100)
        precondition(timeline.position(at: 99) == nil && timeline.position(at: 101) == 1)
        timeline.pause(at: 101)
        precondition(timeline.position(at: 102) == nil)
        timeline.resume(at: 103)
        precondition(timeline.position(at: 102.9) == nil) // Late callback from pause.
        precondition(timeline.position(at: 103.5) == 1.5)
        timeline.pause(at: 104); timeline.pause(at: 105); timeline.resume(at: 106)
        precondition(timeline.position(at: 106) == 2)
        timeline.stop(); timeline.resume(at: 107)
        precondition(timeline.position(at: 107) == nil)

        let store = MacLocalRecordingStore(root: root.appendingPathComponent("OnlineController"))
        var permissionCalls = 0
        var fake: SyntheticOnlineDevice?
        let controller = MacRecordingController(store: store, permission: { permissionCalls += 1; return true },
            factory: { _ in preconditionFailure("Online mode opened the microphone-only recorder") }, onlineFactory: { url in
                let device = SyntheticOnlineDevice(url); fake = device; return device
            })
        precondition(controller.captureMode == .online)
        await controller.start()
        precondition(controller.state == .recording && controller.sessionMode == .online)
        controller.pause(); controller.resume()
        precondition(controller.state == .recording && permissionCalls == 1)
        let first = await controller.stop()
        let empty = try await store.recordings()
        precondition(!first && controller.state == .awaitingSave && empty.isEmpty && fake?.finishes == 1)
        let retry = await controller.stop()
        let saved = try await store.recordings()
        precondition(retry && controller.state == .idle && saved.count == 1 && fake?.finishes == 2)
        let deniedSystem = MacRecordingController(store: store, permission: { true },
            factory: { _ in preconditionFailure("System capture denial silently fell back to microphone") },
            onlineFactory: { _ in throw MacOnlineCaptureError.permission })
        await deniedSystem.start()
        precondition(deniedSystem.state == .idle && deniedSystem.errorMessage != nil)

        let folder = root.appendingPathComponent("OnlineWriter")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let source = folder.appendingPathComponent("online-sources.mov")
        let sink = try MacOnlineAudioSink(url: source)
        precondition(sink.resume(at: 100))
        // Different tones and delayed remote onset, then a two-second pause.
        for phase in 0..<2 {
            for index in 0..<10 {
                try sink.queue.sync {
                    let host = 100 + Double(phase * 3) + Double(index) / 10
                    sink.append(try sample(host: host, frequency: 440), type: .microphone)
                    if phase > 0 || index >= 2 { sink.append(try sample(host: host, frequency: 880), type: .audio) }
                }
                try await Task.sleep(for: .milliseconds(20))
            }
            if phase == 0 {
                sink.pause(at: 101)
                try sink.queue.sync { sink.append(try sample(host: 102, frequency: 1_760), type: .audio) }
                precondition(sink.resume(at: 103))
                try sink.queue.sync { sink.append(try sample(host: 102.9, frequency: 1_760), type: .audio) }
            }
        }
        precondition(sink.power() > -80)
        sink.stop()
        try await sink.finish()
        try await sink.finish() // Finalization is idempotent.
        let original = try Data(contentsOf: source)
        let asset = AVURLAsset(url: source)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        precondition(tracks.count == 2)
        let duration = try await asset.load(.duration).seconds
        precondition(abs(duration - 2) < 0.1)
        try await MacOnlineAudioMaterializer.prepareIfNeeded(in: folder)
        let mixURL = folder.appendingPathComponent("audio.m4a")
        let mix = try AVAudioFile(forReading: mixURL)
        precondition(abs(Double(mix.length) / mix.processingFormat.sampleRate - 2) < 0.1)
        let buffer = AVAudioPCMBuffer(pcmFormat: mix.processingFormat, frameCapacity: AVAudioFrameCount(mix.length))!
        try mix.read(into: buffer)
        let channel = buffer.floatChannelData![0]
        var energy: Double = 0
        for index in 0..<Int(buffer.frameLength) { energy += Double(channel[index] * channel[index]) }
        precondition(energy > 1) // Actual encoded mix is audible, not only a valid header.
        func amplitude(_ frequency: Double) -> Double {
            let start = Int(mix.processingFormat.sampleRate * 0.4)
            let count = Int(mix.processingFormat.sampleRate * 0.2)
            var real = 0.0, imaginary = 0.0
            for offset in 0..<count {
                let index = start + offset
                let phase = Double(index) * 2 * .pi * frequency / mix.processingFormat.sampleRate
                real += Double(channel[index]) * cos(phase)
                imaginary += Double(channel[index]) * sin(phase)
            }
            return 2 * hypot(real, imaginary) / Double(count)
        }
        precondition(amplitude(440) > 0.04 && amplitude(880) > 0.04)
        precondition(amplitude(1_760) < 0.01)
        try await MacOnlineAudioMaterializer.prepareIfNeeded(in: folder)
        let sourceAfterExport = try Data(contentsOf: source)
        precondition(sourceAfterExport == original)

        // Closed online source can recover through the same durable store path.
        let recoveryStore = MacLocalRecordingStore(root: root.appendingPathComponent("OnlineRecovery"))
        let draft = MacCaptureDraft(id: UUID(), createdAt: .now, title: "Online sintética", captureMode: .online)
        let audioURL = try await recoveryStore.begin(draft)
        try original.write(to: audioURL.deletingLastPathComponent().appendingPathComponent("online-sources.mov"))
        let recovered = try await recoveryStore.recordings(recoverInterrupted: true)
        precondition(recovered.count == 1 && recovered[0].envelope.id == draft.id)
        let repeated = try await recoveryStore.recordings(recoverInterrupted: true)
        precondition(repeated.count == 1 && repeated[0].envelope.audio == recovered[0].envelope.audio)

        let incompleteFolder = root.appendingPathComponent("OnlineMissingSource")
        try FileManager.default.createDirectory(at: incompleteFolder, withIntermediateDirectories: true)
        let incomplete = try MacOnlineAudioSink(url: incompleteFolder.appendingPathComponent("online-sources.mov"))
        precondition(incomplete.resume(at: 100))
        try incomplete.queue.sync { incomplete.append(try sample(host: 100, frequency: 440), type: .microphone) }
        try await incomplete.finish()
        try await MacOnlineAudioMaterializer.prepareIfNeeded(in: incompleteFolder)
        precondition(FileManager.default.fileExists(atPath: incompleteFolder.appendingPathComponent("audio.m4a").path))
        let noMicFolder = root.appendingPathComponent("OnlineMissingMicrophone")
        try FileManager.default.createDirectory(at: noMicFolder, withIntermediateDirectories: true)
        let noMic = try MacOnlineAudioSink(url: noMicFolder.appendingPathComponent("online-sources.mov"))
        precondition(noMic.resume(at: 100))
        try noMic.queue.sync { noMic.append(try sample(host: 100, frequency: 880), type: .audio) }
        do { try await noMic.finish(); preconditionFailure("Missing microphone accepted") }
        catch MacOnlineCaptureError.noAudio {}
        do { try await MacOnlineAudioMaterializer.prepareIfNeeded(in: noMicFolder); preconditionFailure("Remote-only source published as microphone recording") }
        catch MacOnlineCaptureError.noAudio {}
        try await renderPanel(root: root)
        // Fonte esparsa com duas horas no relógio: testa timestamps e a
        // finalização após esse limite, sem simular duas horas de PCM contínuo.
        let longSource = root.appendingPathComponent("two-hour-timeline.mov")
        let longSink = try MacOnlineAudioSink(url: longSource)
        precondition(longSink.resume(at: 100))
        for host in [100.0, 7300.0] {
            try longSink.queue.sync {
                longSink.append(try sample(host: host, frequency: 440), type: .microphone)
                longSink.append(try sample(host: host, frequency: 880), type: .audio)
            }
            try await Task.sleep(for: .milliseconds(40))
        }
        longSink.stop(); try await longSink.finish()
        let longDuration = try await AVURLAsset(url: longSource).load(.duration).seconds
        precondition(abs(longSink.snapshot().elapsed - 7200.1) < 0.2)
        precondition(longDuration.isFinite && longDuration > 0)
        print("PASS: online timeline, source separation, real AAC mix, pause/resume, finalize retry and closed-source recovery. Synthetic signals only; no ScreenCaptureKit permission, microphone, meeting or iCloud accessed.")
    }

    private static func renderPanel(root: URL) async throws {
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        let controller = MacRecordingController(store: MacLocalRecordingStore(root: root.appendingPathComponent("Render")),
            permission: { preconditionFailure("Rendering requested microphone permission") })
        let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("build/online-capture-review-2026-10-27")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for width in [600.0, 800.0] {
            for scheme in [ColorScheme.light, .dark] {
                let view = NSHostingView(rootView: MacRecordingPanel(recording: controller)
                    .frame(width: width, height: 720).environment(\.colorScheme, scheme))
                view.frame = NSRect(x: 0, y: 0, width: width, height: 720)
                view.layoutSubtreeIfNeeded()
                guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw MacOnlineCaptureError.writing }
                view.cacheDisplay(in: view.bounds, to: bitmap)
                guard let png = bitmap.representation(using: .png, properties: [:]) else { throw MacOnlineCaptureError.writing }
                try png.write(to: directory.appendingPathComponent("online-\(Int(width))-\(scheme == .dark ? "dark" : "light").png"))
            }
        }
        precondition(controller.state == .idle)
    }

    nonisolated private static func sample(host: Double, frequency: Double) throws -> CMSampleBuffer {
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_800)!
        pcm.frameLength = 4_800
        for index in 0..<4_800 { pcm.floatChannelData![0][index] = Float(sin(Double(index) * 2 * .pi * frequency / 48_000) * 0.2) }
        var description: CMAudioFormatDescription?
        guard CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault, asbd: format.streamDescription,
            layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil,
            formatDescriptionOut: &description) == noErr, let description else { throw MacOnlineCaptureError.writing }
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 48_000),
            presentationTimeStamp: CMTime(seconds: host, preferredTimescale: 48_000), decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreate(allocator: kCFAllocatorDefault, dataBuffer: nil, dataReady: false,
            makeDataReadyCallback: nil, refcon: nil, formatDescription: description, sampleCount: 4_800,
            sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 0, sampleSizeArray: nil,
            sampleBufferOut: &sample) == noErr, let sample,
            CMSampleBufferSetDataBufferFromAudioBufferList(sample, blockBufferAllocator: kCFAllocatorDefault,
                blockBufferMemoryAllocator: kCFAllocatorDefault, flags: 0, bufferList: pcm.audioBufferList) == noErr,
            CMSampleBufferSetDataReady(sample) == noErr else { throw MacOnlineCaptureError.writing }
        return sample
    }
}
