import AVFAudio
import CryptoKit
import Foundation
import SwiftData

/// Ponto único para inspecionar o áudio capturado. Ele não move, renomeia nem
/// reencoda o original — por design, o arquivo gerado pelo gravador é imutável.
enum RecordingFileManager {
    /// O sandbox pode receber outro identificador quando o iOS reinstala ou
    /// restaura o app. Persistimos a parte estável abaixo de Application
    /// Support, e ainda conseguimos abrir registros das versões anteriores.
    nonisolated static func persistentPath(for url: URL) -> String {
        guard let support = try? FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: false
        ) else {
            return url.path
        }
        let supportPath = support.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        guard path.hasPrefix(supportPath + "/") else { return path }
        return String(path.dropFirst(supportPath.count + 1))
    }

    /// Resolve tanto os novos caminhos relativos quanto os endereços absolutos
    /// legados, sem mover, reencodar ou alterar nenhum áudio.
    nonisolated static func resolvedURL(for storedPath: String) -> URL {
        let directURL = URL(fileURLWithPath: storedPath)
        if FileManager.default.fileExists(atPath: directURL.path) {
            return directURL
        }

        guard let support = try? FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: false
        ) else {
            return directURL
        }

        if !storedPath.hasPrefix("/") {
            return support.appendingPathComponent(storedPath, isDirectory: false)
        }

        let components = directURL.pathComponents
        guard let supportIndex = components.lastIndex(of: "Application Support"),
              supportIndex + 1 < components.count else {
            return directURL
        }
        return components[(supportIndex + 1)...].reduce(support) { partial, component in
            partial.appendingPathComponent(component, isDirectory: false)
        }
    }

    static func makeSessionDirectory(sessionID: UUID = UUID()) throws -> URL {
        let directory = try reportsDirectory(for: sessionID)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// Diretório estável de uma sessão segmentada. Não cria nem altera
    /// arquivos; recovery e captura usam a mesma convenção de localização.
    static func reportsDirectory(for sessionID: UUID) throws -> URL {
        let root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("CapturedSessions", isDirectory: true)
        return root.appendingPathComponent(sessionID.uuidString, isDirectory: true)
    }

    nonisolated static func segmentURL(sequence: Int, in directory: URL) -> URL {
        directory.appendingPathComponent(String(format: "segment-%05d.caf", sequence))
    }

    nonisolated static func segmentTemporaryURL(sequence: Int, in directory: URL) -> URL {
        segmentURL(sequence: sequence, in: directory).appendingPathExtension("tmp")
    }
    static func makeImmutableAudioURL() throws -> URL {
        let root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("OriginalAudio", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root.appendingPathComponent("recording-\(UUID().uuidString).m4a")
    }

    static func availableSpace() -> Int64 {
        (try? URL(fileURLWithPath: NSHomeDirectory())
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage) ?? 0
    }

    static func makeAsset(for draft: RecordingDraft) -> AudioAsset {
        let bytes = draft.isSegmentedCapture ? directorySize(at: draft.url) : fileSize(at: draft.url)
        let checksumURL = draft.isSegmentedCapture ? draft.url.appendingPathComponent("manifest.json") : draft.url
        return AudioAsset(
            relativeFilePath: persistentPath(for: draft.url),
            format: draft.isSegmentedCapture ? "caf-segments" : "m4a",
            fileSize: bytes,
            duration: draft.duration,
            checksum: checksum(of: checksumURL)
        )
    }

    /// `AVAudioRecorder.currentTime` pode ser zerado após uma sessão longa em
    /// segundo plano mesmo quando o container M4A foi finalizado corretamente.
    /// O arquivo fechado é a fonte de verdade para duração e nunca é alterado.
    nonisolated static func duration(of audioURL: URL) -> TimeInterval? {
        guard let file = try? AVAudioFile(forReading: audioURL) else { return nil }
        let sampleRate = file.processingFormat.sampleRate
        guard sampleRate > 0 else { return nil }
        let duration = Double(file.length) / sampleRate
        return duration.isFinite && duration > 0 ? duration : nil
    }

    /// Repara metadados das versões cuja duração diverge do arquivo original.
    /// É seguro reexecutar e só atualiza metadados locais, sem tocar no áudio.
    @discardableResult
    static func reconcileDuration(for recording: Recording, in modelContext: ModelContext) -> Bool {
        // O vínculo da versão recebida usa a duração imutável da origem.
        guard recording.cloudSourceEnvelopeData == nil else { return false }
        guard let measured = duration(of: resolvedURL(for: recording.originalAudioPath)) else {
            return false
        }
        let needsRepair = recording.duration <= 0.1 || abs(measured - recording.duration) > 1
        guard needsRepair else { return false }

        recording.duration = measured
        recording.audioAsset?.duration = measured
        recording.endedAt = (recording.startedAt ?? recording.createdAt).addingTimeInterval(measured)
        try? modelContext.save()
        return true
    }

    /// Atualiza somente a referência do banco depois de comprovar que o mesmo
    /// arquivo está presente no sandbox atual. É uma migração segura e idempotente.
    @discardableResult
    static func reconcileAudioLocation(for recording: Recording, in modelContext: ModelContext) -> Bool {
        let resolvedURL = resolvedURL(for: recording.originalAudioPath)
        guard FileManager.default.fileExists(atPath: resolvedURL.path) else { return false }

        let canonicalPath = persistentPath(for: resolvedURL)
        let needsRecordingUpdate = recording.originalAudioPath != canonicalPath
        let needsAssetUpdate = recording.audioAsset?.relativeFilePath != canonicalPath
        guard needsRecordingUpdate || needsAssetUpdate else { return false }

        recording.originalAudioPath = canonicalPath
        recording.audioAsset?.relativeFilePath = canonicalPath
        try? modelContext.save()
        return true
    }

    private static func fileSize(at url: URL) -> Int64 {
        Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }

    private static func directorySize(at url: URL) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        return enumerator.compactMap { candidate in
            guard let candidate = candidate as? URL else { return nil }
            return Int64((try? candidate.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        .reduce(0, +)
    }

    nonisolated static func checksum(of url: URL) -> String? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func storageUsage() -> Int64 {
        guard let appSupport = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false) else { return 0 }
        return ["OriginalAudio", "CapturedSessions"].reduce(0) { partial, name in
            let root = appSupport.appendingPathComponent(name, isDirectory: true)
            guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey]) else { return partial }
            let sizes: [Int64] = enumerator.compactMap { url in
                guard let url = url as? URL else { return nil }
                let values = try? url.resourceValues(forKeys: [.fileSizeKey])
                return values?.fileSize.map(Int64.init)
            }
            return partial + sizes.reduce(0, +)
        }
    }
}
