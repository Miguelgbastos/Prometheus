import AVFoundation
import CryptoKit
import Foundation

nonisolated enum ExternalAudioImportError: LocalizedError {
    case unsupported, invalid, tooLarge, changed, captureActive, conflict
    var errorDescription: String? {
        switch self {
        case .unsupported: "Escolha um áudio M4A, MP3, WAV, AIFF, CAF ou AAC compatível."
        case .invalid: "Não foi possível ler o áudio completo. O arquivo pode estar vazio, danificado ou protegido."
        case .tooLarge: "Importe um arquivo de até 2 GB e 12 horas."
        case .changed: "O arquivo mudou durante a importação. Escolha-o novamente."
        case .captureActive: "Finalize a gravação antes de importar áudio."
        case .conflict: "Não foi possível confirmar esta importação com segurança. Nenhuma reunião existente foi substituída."
        }
    }
}

nonisolated struct ExternalAudioImportManifest: Codable, Equatable, Sendable {
    var version = 1
    let id: UUID
    let sourceName: String
    let sourceExtension: String
    let sourceHash: String
    let sourceBytes: Int64
    let audioHash: String
    let audioBytes: Int64
    let duration: Double
    let converted: Bool
    var isValid: Bool {
        version == 1 && ExternalAudioImport.formats.contains(sourceExtension)
            && !sourceName.isEmpty && sourceName.count <= 255
            && [sourceHash, audioHash].allSatisfy { $0.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil }
            && sourceBytes > 0 && sourceBytes <= ExternalAudioImport.maximumBytes
            && audioBytes > 0 && audioBytes <= ExternalAudioImport.maximumBytes
            && duration.isFinite && duration > 0 && duration <= 43_200
    }
}

nonisolated struct PreparedExternalAudio: Identifiable, Sendable {
    let manifest: ExternalAudioImportManifest
    let directory: URL
    var id: UUID { manifest.id }
    var audioURL: URL { directory.appendingPathComponent("audio.m4a") }
    var suggestedTitle: String { String(URL(fileURLWithPath: manifest.sourceName).deletingPathExtension().lastPathComponent.prefix(512)) }
}

/// No external bookmarks or source URLs are persisted. Originals are copied
/// unchanged; non-AAC formats get a separate, immutable processing copy.
nonisolated enum ExternalAudioImport {
    static let maximumBytes: Int64 = 2_000_000_000
    static let formats: Set<String> = ["m4a", "mp3", "wav", "aiff", "aif", "caf", "aac"]
    static func stagingRoot() throws -> URL {
        try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: true).appendingPathComponent("AudioImportStaging", isDirectory: true)
    }
    static func prepare(_ source: URL, root: URL? = nil) async throws -> PreparedExternalAudio {
        guard source.isFileURL, formats.contains(source.pathExtension.lowercased()) else { throw ExternalAudioImportError.unsupported }
        let id = UUID(), root = try root ?? stagingRoot()
        let directory = root.appendingPathComponent(id.uuidString.lowercased(), isDirectory: true)
        var ready = false
        defer { if !ready { try? FileManager.default.removeItem(at: directory) } }
        let ext = source.pathExtension.lowercased()
        let worker = Task.detached(priority: .utility) {
            try Task.checkCancellation()
            let info = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey])
            guard info.isRegularFile == true, info.isSymbolicLink != true else { throw ExternalAudioImportError.invalid }
            guard let size = info.fileSize, size > 0 else { throw ExternalAudioImportError.invalid }
            guard Int64(size) <= maximumBytes else { throw ExternalAudioImportError.tooLarge }
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            let copy = directory.appendingPathComponent("source.\(ext)")
            try copyFile(source, to: copy)
            let after = try source.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            guard info.fileSize == after.fileSize, info.contentModificationDate == after.contentModificationDate else {
                throw ExternalAudioImportError.changed
            }
            return (try digest(copy), Int64(size))
        }
        let (sourceHash, sourceBytes) = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
        try Task.checkCancellation()
        let copy = directory.appendingPathComponent("source.\(ext)")
        let asset = AVURLAsset(url: copy)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        let video = try await asset.loadTracks(withMediaType: .video)
        guard tracks.count == 1, video.isEmpty else { throw ExternalAudioImportError.invalid }
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite && duration > 0 else { throw ExternalAudioImportError.invalid }
        guard duration <= 43_200 else { throw ExternalAudioImportError.tooLarge }
        let audio = directory.appendingPathComponent("audio.m4a")
        let format = try AVAudioFile(forReading: copy).fileFormat
        let passthrough = ext == "m4a" && (format.settings[AVFormatIDKey] as? NSNumber)?.uint32Value == kAudioFormatMPEG4AAC
        if passthrough {
            let task = Task.detached(priority: .utility) { try copyFile(copy, to: audio) }
            try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        } else {
            guard let exporter = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
                throw ExternalAudioImportError.invalid
            }
            try await exporter.export(to: audio, as: .m4a)
        }
        try Task.checkCancellation()
        let validation = Task.detached(priority: .utility) {
            let file = try AVAudioFile(forReading: audio)
            let measured = Double(file.length) / file.processingFormat.sampleRate
            guard measured.isFinite, measured > 0, abs(measured - duration) <= max(1, duration * 0.001),
                  let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4_096) else { throw ExternalAudioImportError.invalid }
            try file.read(into: buffer)
            guard buffer.frameLength > 0 else { throw ExternalAudioImportError.invalid }
            return (try digest(audio), try audio.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0, measured)
        }
        let (audioHash, bytes, measured) = try await withTaskCancellationHandler { try await validation.value } onCancel: { validation.cancel() }
        let manifest = ExternalAudioImportManifest(id: id, sourceName: String(source.lastPathComponent.prefix(255)),
            sourceExtension: ext, sourceHash: sourceHash, sourceBytes: sourceBytes,
            audioHash: audioHash, audioBytes: Int64(bytes), duration: measured, converted: !passthrough)
        guard manifest.isValid else { throw ExternalAudioImportError.invalid }
        try JSONEncoder().encode(manifest).write(to: directory.appendingPathComponent("import.json"), options: .atomic)
        try Task.checkCancellation()
        ready = true
        return .init(manifest: manifest, directory: directory)
    }
    static func manifest(in directory: URL) throws -> ExternalAudioImportManifest {
        let url = directory.appendingPathComponent("import.json")
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true, (info.fileSize ?? .max) < 16_384 else { throw ExternalAudioImportError.invalid }
        let value = try JSONDecoder().decode(ExternalAudioImportManifest.self, from: Data(contentsOf: url))
        guard value.isValid else { throw ExternalAudioImportError.invalid }
        return value
    }
    static func publish(_ prepared: PreparedExternalAudio, beneath root: URL) async throws -> URL {
        let task = Task.detached(priority: .utility) {
            try Task.checkCancellation()
            let value = try manifest(in: prepared.directory)
            guard value == prepared.manifest else { throw ExternalAudioImportError.changed }
            let destination = root.appendingPathComponent(value.id.uuidString.lowercased(), isDirectory: true)
            if FileManager.default.fileExists(atPath: destination.path) {
                guard try manifest(in: destination) == value,
                      try digest(destination.appendingPathComponent("audio.m4a")) == value.audioHash else {
                    throw ExternalAudioImportError.conflict
                }
                return destination
            }
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let staging = root.appendingPathComponent(".import-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: staging) }
            for name in ["source.\(value.sourceExtension)", "audio.m4a", "import.json"] {
                try copyFile(prepared.directory.appendingPathComponent(name), to: staging.appendingPathComponent(name))
            }
            guard try digest(staging.appendingPathComponent("source.\(value.sourceExtension)")) == value.sourceHash,
                  try digest(staging.appendingPathComponent("audio.m4a")) == value.audioHash else { throw ExternalAudioImportError.changed }
            try Task.checkCancellation()
            try FileManager.default.moveItem(at: staging, to: destination)
            return destination
        }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }
    static func discard(_ prepared: PreparedExternalAudio) throws {
        guard prepared.directory.lastPathComponent == prepared.id.uuidString.lowercased(),
              try manifest(in: prepared.directory) == prepared.manifest else { throw ExternalAudioImportError.conflict }
        try FileManager.default.removeItem(at: prepared.directory)
    }
    static func discardUncommitted(_ prepared: PreparedExternalAudio, beneath root: URL) throws {
        let destination = root.appendingPathComponent(prepared.id.uuidString.lowercased(), isDirectory: true)
        guard FileManager.default.fileExists(atPath: destination.path) else { return }
        guard try destination.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true,
              try manifest(in: destination) == prepared.manifest else { throw ExternalAudioImportError.conflict }
        try FileManager.default.removeItem(at: destination)
    }
    static func digest(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url); defer { try? handle.close() }
        var hash = SHA256(), count: Int64 = 0
        while let data = try handle.read(upToCount: 1_048_576), !data.isEmpty {
            try Task.checkCancellation(); count += Int64(data.count)
            guard count <= maximumBytes else { throw ExternalAudioImportError.tooLarge }
            hash.update(data: data)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
    private static func copyFile(_ source: URL, to target: URL) throws {
        guard FileManager.default.createFile(atPath: target.path, contents: nil) else { throw ExternalAudioImportError.conflict }
        let input = try FileHandle(forReadingFrom: source), output = try FileHandle(forWritingTo: target)
        defer { try? input.close(); try? output.close() }
        var count: Int64 = 0
        while let data = try input.read(upToCount: 1_048_576), !data.isEmpty {
            count += Int64(data.count)
            guard count <= maximumBytes else { throw ExternalAudioImportError.tooLarge }
            try Task.checkCancellation(); try output.write(contentsOf: data)
        }
        try output.synchronize()
    }

    static func localSourceURL(beside audio: URL) -> URL? {
        guard audio.lastPathComponent == "audio.m4a",
              let receipt = try? manifest(in: audio.deletingLastPathComponent()) else { return nil }
        let source = audio.deletingLastPathComponent().appendingPathComponent("source.\(receipt.sourceExtension)")
        guard let info = try? source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              info.isRegularFile == true, info.isSymbolicLink != true, Int64(info.fileSize ?? -1) == receipt.sourceBytes else { return nil }
        return source
    }
}
