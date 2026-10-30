import AVFoundation
import CryptoKit
import Foundation

// Fachada mínima de inspeção de arquivos para compilar o núcleo iOS sem
// SwiftData/captura de microfone; a sequência de writers é o código real.
enum RecordingFileManager {
    nonisolated static func duration(of url: URL) -> TimeInterval? {
        guard let file = try? AVAudioFile(forReading: url), file.processingFormat.sampleRate > 0 else { return nil }
        return Double(file.length) / file.processingFormat.sampleRate
    }
}
@MainActor final class ContinuationDeviceFixture: M4ARecordingDevice {
    let url: URL
    var currentTime: TimeInterval = 0
    var isRecording = false
    var isMeteringEnabled = false
    weak var delegate: (any AVAudioRecorderDelegate)?
    var recordCount = 0
    var stopCount = 0
    let accept: Bool
    init(url: URL, accept: Bool = true) { self.url = url; self.accept = accept }
    func record() -> Bool {
        recordCount += 1
        guard accept else { return false }
        do {
            let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 22_050)!
            buffer.frameLength = 22_050
            for index in 0..<22_050 { buffer.floatChannelData![0][index] = Float(sin(Double(index) / 15) * 0.2) }
            let output = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64_000])
            try output.write(from: buffer)
        } catch { return false }
        isRecording = true
        return true
    }
    func stop() { stopCount += 1; currentTime = 0; isRecording = false }
    func updateMeters() {}
    func averagePower(forChannel channelNumber: Int) -> Float { -15 }
}
@main struct M4AContinuationChecks {
    @MainActor static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("m4a-call-check-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = root.appendingPathComponent("recording-\(UUID()).m4a.parts", isDirectory: true)
        let session = UUID()
        var devices: [ContinuationDeviceFixture] = []
        let recorder = try M4AContinuationRecorder(directory: directory, sessionID: session, createdAt: .now) { url, _ in
            let device = ContinuationDeviceFixture(url: url, accept: devices.count != 1)
            devices.append(device); return device
        }
        try recorder.record()
        devices[0].currentTime = 0.5
        let elapsed = recorder.currentTime
        let hash = SHA256.hash(data: try Data(contentsOf: devices[0].url))
        devices[0].currentTime = 0; devices[0].isRecording = false
        try recorder.pause(reason: "systemInterruption")
        precondition(recorder.currentTime >= elapsed)
        do { try recorder.record(); preconditionFailure("Aceitou writer recusado") } catch {}
        precondition(recorder.activeRecorderID == nil && recorder.currentTime >= elapsed)
        try recorder.record(); try recorder.record()
        precondition(devices.count == 3 && devices[0].recordCount == 1 && devices[2].recordCount == 1)
        devices[2].currentTime = 0.5
        precondition(recorder.currentTime >= elapsed + 0.49)
        let final = try await recorder.finish()
        precondition(final.duration >= 0.9 && final.duration <= 1.2)
        let original = try Data(contentsOf: devices[0].url)
        precondition(SHA256.hash(data: original) == hash)
        let manifest = try M4AContinuationManifest.read(directory)
        precondition(manifest.sessionID == session && manifest.confirmedPartNames.count == 2)
        let finalBytes = try Data(contentsOf: final.url)
        let reopened = try await M4AContinuationAssembly.assemble(directory)
        precondition(reopened.url == final.url && reopened.duration == final.duration)
        let afterRecovery = try Data(contentsOf: final.url)
        precondition(afterRecovery == finalBytes)
        do { try recorder.record(); preconditionFailure("Reabriu sessão já finalizada") } catch {}
        print("PASS: interrupção/reset do relógio, writer recusado, retomada em nova parte da mesma sessão, tempo acumulado, montagem M4A (\(manifest.assemblyMethod ?? "unknown")), recuperação idempotente e bytes originais preservados. Sem microfone ou ligação real.")
    }
}
