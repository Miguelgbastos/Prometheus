import AVFoundation
import Foundation

@MainActor protocol M4ARecordingDevice: AnyObject {
    var currentTime: TimeInterval { get }
    var isRecording: Bool { get }
    var isMeteringEnabled: Bool { get set }
    var delegate: (any AVAudioRecorderDelegate)? { get set }
    func record() -> Bool
    func stop()
    func updateMeters()
    func averagePower(forChannel channelNumber: Int) -> Float
}
extension AVAudioRecorder: M4ARecordingDevice {}

nonisolated struct M4AContinuationManifest: Codable, Sendable {
    var schemaVersion = 1
    let sessionID: UUID
    let createdAt: Date
    var partNames: [String]
    var confirmedPartNames: [String] = []
    var assemblyMethod: String? = nil
    var events: [Event]
    struct Event: Codable, Sendable {
        let name: String
        let elapsed: TimeInterval
        let occurredAt: Date
    }
    static let fileName = "aac-continuation.json"
    static func read(_ directory: URL) throws -> Self {
        guard try directory.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
            throw RecordingError.couldNotCreateRecoveryJournal
        }
        let url = directory.appendingPathComponent(fileName)
        guard try url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
            throw RecordingError.couldNotCreateRecoveryJournal
        }
        guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 1_024 * 1_024 else {
            throw RecordingError.couldNotCreateRecoveryJournal
        }
        let value = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
        guard value.schemaVersion == 1, value.partNames.count <= 10_000,
              Set(value.partNames).count == value.partNames.count,
              value.partNames.allSatisfy({ name in
                  name.hasPrefix("part-") && name.hasSuffix(".m4a")
                      && UUID(uuidString: String(name.dropFirst(5).dropLast(4))) != nil
              }) else { throw RecordingError.couldNotCreateRecoveryJournal }
        guard Set(value.confirmedPartNames).isSubset(of: Set(value.partNames)) else { throw RecordingError.couldNotCreateRecoveryJournal }
        for name in value.partNames {
            let part = directory.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: part.path) {
                let values = try part.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey])
                guard values.isSymbolicLink != true, values.isRegularFile == true else { throw RecordingError.couldNotCreateRecoveryJournal }
            } else if value.confirmedPartNames.contains(name) { throw RecordingError.couldNotCreateRecoveryJournal }
        }
        return value
    }
    func write(_ directory: URL) throws {
        try JSONEncoder().encode(self).write(to: directory.appendingPathComponent(Self.fileName), options: .atomic)
    }
    static func contains(_ directory: URL) -> Bool {
        directory.pathExtension == "parts"
            && FileManager.default.fileExists(atPath: directory.appendingPathComponent(fileName).path)
    }
    func measuredDuration(in directory: URL) -> TimeInterval {
        partNames.reduce(0) { $0 + (RecordingFileManager.duration(of: directory.appendingPathComponent($1)) ?? 0) }
    }
}

/// Uma sessão lógica, vários writers AAC descartáveis. Nunca volta a chamar
/// record() em um writer fechado/interrompido, nem abre um caminho já usado.
@MainActor final class M4AContinuationRecorder {
    typealias Factory = @MainActor (URL, [String: Any]) throws -> any M4ARecordingDevice
    let directory: URL
    private(set) var manifest: M4AContinuationManifest
    private let factory: Factory
    private weak var delegate: (any AVAudioRecorderDelegate)?
    private var active: (any M4ARecordingDevice)?
    private var sealedDuration: TimeInterval = 0
    private var lastReported: TimeInterval = 0
    var activeRecorderID: ObjectIdentifier? { active.map(ObjectIdentifier.init) }
    var isRecording: Bool { active?.isRecording == true }

    init(directory: URL, sessionID: UUID, createdAt: Date, delegate: (any AVAudioRecorderDelegate)? = nil,
         factory: @escaping Factory = { try AVAudioRecorder(url: $0, settings: $1) }) throws {
        self.directory = directory; self.factory = factory; self.delegate = delegate
        manifest = .init(sessionID: sessionID, createdAt: createdAt, partNames: [], events: [])
        // Não reutiliza uma sessão/caminho anterior nem reabre originais.
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        try manifest.write(directory)
    }
    var currentTime: TimeInterval {
        let raw = active?.currentTime ?? 0
        lastReported = max(lastReported, sealedDuration + (raw.isFinite ? max(0, raw) : 0))
        return lastReported
    }
    func record() throws {
        guard active == nil else { return }
        guard !FileManager.default.fileExists(atPath: directory.deletingPathExtension().path) else {
            throw RecordingError.couldNotStart
        }
        let name = "part-\(UUID().uuidString).m4a"
        let url = directory.appendingPathComponent(name)
        guard !FileManager.default.fileExists(atPath: url.path) else { throw RecordingError.couldNotStart }
        // Diário precede a abertura do arquivo: mesmo uma falha/crash deixa
        // a relação entre todas as partes recuperável e na ordem correta.
        manifest.partNames.append(name)
        manifest.events.append(.init(name: "beginPart", elapsed: currentTime, occurredAt: .now))
        try manifest.write(directory)
        let recorder = try factory(url, [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100,
            AVNumberOfChannelsKey: 1, AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue, AVEncoderBitRateKey: 64_000])
        recorder.delegate = delegate; recorder.isMeteringEnabled = true
        guard recorder.record() else { recorder.stop(); throw RecordingError.couldNotStart }
        manifest.confirmedPartNames.append(name)
        manifest.events.append(.init(name: "partStarted", elapsed: currentTime, occurredAt: .now))
        do { try manifest.write(directory) }
        catch { recorder.stop(); throw error }
        active = recorder
    }
    func pause(reason: String) throws {
        guard let recorder = active else { return }
        _ = currentTime
        // Retira a identidade ANTES de stop(), ignorando callbacks atrasados.
        active = nil
        recorder.stop()
        sealedDuration = manifest.measuredDuration(in: directory)
        lastReported = max(lastReported, sealedDuration)
        manifest.events.append(.init(name: reason, elapsed: currentTime, occurredAt: .now))
        try manifest.write(directory)
    }
    func updateMeters() { active?.updateMeters() }
    func averagePower(forChannel channelNumber: Int) -> Float { active?.averagePower(forChannel: channelNumber) ?? -160 }
    func finish() async throws -> (url: URL, duration: TimeInterval) {
        try pause(reason: "stop")
        return try await M4AContinuationAssembly.assemble(directory)
    }
}

@MainActor enum M4AContinuationAssembly {
    static func assemble(_ directory: URL) async throws -> (url: URL, duration: TimeInterval) {
        var manifest = try M4AContinuationManifest.read(directory)
        let root = directory.deletingLastPathComponent()
        let output = directory.deletingPathExtension()
        guard directory.pathExtension == "parts", output.pathExtension == "m4a",
              output.deletingLastPathComponent() == root else { throw RecordingError.couldNotStart }
        var parts: [URL] = []
        for name in manifest.partNames {
            let url = directory.appendingPathComponent(name)
            // Um start recusado pode não criar arquivo. Conteúdo não vazio
            // ilegível nunca é descartado silenciosamente da reunião.
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            let values = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey])
            guard values.isSymbolicLink != true, values.isRegularFile == true else { throw RecordingError.couldNotStart }
            if (RecordingFileManager.duration(of: url) ?? 0) > 0 { parts.append(url) }
            else if (values.fileSize ?? 0) > 4_096 { throw RecordingError.couldNotStart }
        }
        guard !parts.isEmpty else { throw RecordingError.couldNotStart }
        let expectedDuration = manifest.measuredDuration(in: directory)
        if FileManager.default.fileExists(atPath: output.path) {
            guard try output.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
                throw RecordingError.couldNotStart
            }
            guard let duration = RecordingFileManager.duration(of: output), abs(duration - expectedDuration) <= 0.5 else {
                throw RecordingError.couldNotStart
            }
            return (output, duration)
        }
        let temporary = directory.appendingPathComponent("joined-\(UUID()).m4a")
        defer { try? FileManager.default.removeItem(at: temporary) }
        if parts.count == 1 {
            try FileManager.default.copyItem(at: parts[0], to: temporary)
            manifest.assemblyMethod = "copy"
        }
        else {
            let composition = AVMutableComposition()
            guard let destination = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                throw RecordingError.couldNotStart
            }
            var cursor = CMTime.zero
            for part in parts {
                try Task.checkCancellation()
                let asset = AVURLAsset(url: part)
                guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw RecordingError.couldNotStart }
                let range = try await track.load(.timeRange)
                try destination.insertTimeRange(range, of: track, at: cursor)
                cursor = cursor + range.duration
            }
            // Contêiner de leitura: as partes AAC originais permanecem intactas.
            guard let exporter = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else {
                throw RecordingError.couldNotStart
            }
            do {
                try await exporter.export(to: temporary, as: .m4a)
                manifest.assemblyMethod = "passthrough"
            } catch let error as NSError where error.domain == AVFoundationErrorDomain && error.code == -11838 {
                // Alguns sistemas recusam passthrough AAC composto em M4A.
                // A cópia de reprodução pode ser codificada pelo framework;
                // todas as partes captadas permanecem byte a byte intactas.
                try? FileManager.default.removeItem(at: temporary)
                guard let compatible = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetAppleM4A) else { throw error }
                try await compatible.export(to: temporary, as: .m4a)
                manifest.assemblyMethod = "appleM4A-playback-copy"
            }
        }
        guard let duration = RecordingFileManager.duration(of: temporary), abs(duration - expectedDuration) <= 0.5 else {
            throw RecordingError.couldNotStart
        }
        guard !FileManager.default.fileExists(atPath: output.path) else { throw RecordingError.couldNotStart }
        try manifest.write(directory)
        try FileManager.default.moveItem(at: temporary, to: output)
        return (output, duration)
    }
}
