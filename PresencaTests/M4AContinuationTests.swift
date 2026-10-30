import AVFoundation
import CryptoKit
import Foundation
import Testing
@testable import Prometheus

@MainActor private final class ContinuationRecorderFixture: M4ARecordingDevice {
    let url: URL
    var currentTime: TimeInterval = 0
    var isRecording = false
    var isMeteringEnabled = false
    weak var delegate: (any AVAudioRecorderDelegate)?
    var recordCalls = 0
    var stopCalls = 0
    let acceptsStart: Bool
    init(url: URL, acceptsStart: Bool = true) { self.url = url; self.acceptsStart = acceptsStart }
    func record() -> Bool {
        recordCalls += 1
        guard acceptsStart else { return false }
        do { try Self.makeAudio(url) } catch { return false }
        isRecording = true
        return true
    }
    func stop() { stopCalls += 1; currentTime = 0; isRecording = false }
    func updateMeters() {}
    func averagePower(forChannel channelNumber: Int) -> Float { -12 }
    static func makeAudio(_ url: URL) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 22_050)!
        buffer.frameLength = 22_050
        for index in 0..<22_050 { buffer.floatChannelData![0][index] = Float(sin(Double(index) / 15) * 0.15) }
        let output = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64_000])
        try output.write(from: buffer)
    }
}

@MainActor struct M4AContinuationTests {
    @Test func interruptionNeverReusesWriterOrResetsSessionAndElapsed() async throws {
        let root = try temporaryRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let directory = root.appendingPathComponent("recording-\(UUID()).m4a.parts", isDirectory: true)
        let session = UUID()
        var devices: [ContinuationRecorderFixture] = []
        let recorder = try M4AContinuationRecorder(directory: directory, sessionID: session, createdAt: .now) { url, _ in
            let device = ContinuationRecorderFixture(url: url); devices.append(device); return device
        }
        try recorder.record()
        devices[0].currentTime = 0.5
        let beforeCall = recorder.currentTime
        let original = try Data(contentsOf: devices[0].url)
        // iOS/encoder perdeu seu relógio enquanto o app recebia a ligação.
        devices[0].currentTime = 0
        devices[0].isRecording = false
        try recorder.pause(reason: "systemInterruption")
        #expect(recorder.currentTime >= beforeCall)
        try recorder.record()
        try recorder.record() // duplo toque não cria uma terceira parte
        #expect(devices.count == 2)
        #expect(devices[0].url != devices[1].url && devices[0].recordCalls == 1 && devices[0].stopCalls == 1)
        #expect(recorder.manifest.sessionID == session)
        #expect(recorder.currentTime >= beforeCall)
        devices[1].currentTime = 0.5
        #expect(recorder.currentTime >= beforeCall + 0.49)
        let final = try await recorder.finish()
        #expect(final.duration >= 0.9 && final.duration <= 1.2)
        #expect(try Data(contentsOf: devices[0].url) == original)
        let reopened = try M4AContinuationManifest.read(directory)
        #expect(reopened.sessionID == session && reopened.partNames.count == 2)
        #expect(reopened.events.contains(where: { $0.name == "systemInterruption" }))
        let bytes = try Data(contentsOf: final.url)
        let recovered = try await M4AContinuationAssembly.assemble(directory)
        #expect(recovered.url == final.url && recovered.duration == final.duration)
        #expect(try Data(contentsOf: final.url) == bytes)
    }

    @Test func refusedResumePreservesFirstPartAndAllowsRetry() async throws {
        let root = try temporaryRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let directory = root.appendingPathComponent("recording-\(UUID()).m4a.parts", isDirectory: true)
        var devices: [ContinuationRecorderFixture] = []
        let recorder = try M4AContinuationRecorder(directory: directory, sessionID: UUID(), createdAt: .now) { url, _ in
            let device = ContinuationRecorderFixture(url: url, acceptsStart: devices.count != 1)
            devices.append(device); return device
        }
        try recorder.record(); devices[0].currentTime = 0.5
        try recorder.pause(reason: "systemInterruption")
        let hash = SHA256.hash(data: try Data(contentsOf: devices[0].url))
        do { try recorder.record(); Issue.record("Aceitou retomada recusada") } catch {}
        #expect(recorder.activeRecorderID == nil)
        #expect(recorder.currentTime >= 0.49)
        try recorder.record()
        #expect(devices.count == 3 && devices[0].recordCalls == 1 && devices[2].recordCalls == 1)
        let final = try await recorder.finish()
        #expect(final.duration >= 0.9)
        let preserved = try Data(contentsOf: devices[0].url)
        #expect(SHA256.hash(data: preserved) == hash)
    }

    @Test func completedPartsRecoverInOrderWithoutAnActiveRecorder() async throws {
        let root = try temporaryRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let directory = root.appendingPathComponent("recording-\(UUID()).m4a.parts", isDirectory: true)
        let session = UUID()
        let recorder = try M4AContinuationRecorder(directory: directory, sessionID: session, createdAt: .now) { url, _ in
            ContinuationRecorderFixture(url: url)
        }
        try recorder.record(); try recorder.pause(reason: "systemInterruption")
        try recorder.record(); try recorder.pause(reason: "systemInterruption")
        let saved = try M4AContinuationManifest.read(directory)
        let sourceBytes = try saved.partNames.map { try Data(contentsOf: directory.appendingPathComponent($0)) }
        let final = try await M4AContinuationAssembly.assemble(directory)
        #expect(final.url.pathExtension == "m4a" && final.duration >= 0.9)
        for (index, name) in saved.partNames.enumerated() {
            #expect(try Data(contentsOf: directory.appendingPathComponent(name)) == sourceBytes[index])
        }
        #expect(try M4AContinuationManifest.read(directory).sessionID == session)
    }

    @Test func missingConfirmedPartNeverBecomesASuccessfulPartialRecording() async throws {
        let root = try temporaryRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let directory = root.appendingPathComponent("recording-\(UUID()).m4a.parts", isDirectory: true)
        let recorder = try M4AContinuationRecorder(directory: directory, sessionID: UUID(), createdAt: .now) { url, _ in ContinuationRecorderFixture(url: url) }
        try recorder.record(); try recorder.pause(reason: "systemInterruption")
        try recorder.record(); try recorder.pause(reason: "stop")
        let first = directory.appendingPathComponent(recorder.manifest.partNames[0])
        let second = directory.appendingPathComponent(recorder.manifest.partNames[1])
        let preserved = try Data(contentsOf: second)
        try FileManager.default.removeItem(at: first) // apenas fixture sintética
        do { _ = try await M4AContinuationAssembly.assemble(directory); Issue.record("Ignorou parte confirmada ausente") }
        catch {}
        #expect(!FileManager.default.fileExists(atPath: directory.deletingPathExtension().path))
        #expect(try Data(contentsOf: second) == preserved)
    }

    private func temporaryRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("call-continuation-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }
}
