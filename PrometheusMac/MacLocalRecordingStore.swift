import AVFoundation
import CryptoKit
import Foundation

nonisolated struct MacCaptureDraft: Codable, Sendable, Equatable {
    let id: UUID
    let createdAt: Date
    let title: String
    var languageIdentifier: String? = nil
    var timeZoneIdentifier: String? = nil
    var captureMode: MacCaptureMode? = nil
    var importedSourceHash: String? = nil
}

nonisolated struct MacLocalRecording: Sendable {
    let envelope: CloudRecordingEnvelope
    let directory: URL
}

nonisolated enum MacCaptureError: LocalizedError {
    case microphoneDenied, couldNotStart, invalidAudio, unfinishedRecording
    var errorDescription: String? {
        switch self {
        case .microphoneDenied: "Permita o microfone para o Prometheus em Ajustes do Sistema › Privacidade e Segurança › Microfone."
        case .couldNotStart: "Não foi possível iniciar o microfone. Confira o dispositivo de entrada nos Ajustes de Som do Mac."
        case .invalidAudio: "O áudio ainda não pôde ser finalizado. Os arquivos foram preservados neste Mac para recuperação."
        case .unfinishedRecording: "Há uma gravação aguardando salvamento. Salve-a antes de iniciar outra."
        }
    }
}

/// Destino efetivo do recibo, sem guardar o identificador bruto da conta.
nonisolated struct MacCloudPublicationScope: Codable, Sendable, Equatable {
    let container: String
    let environment: String
    let accountHash: String
}

nonisolated private struct MacCloudUploadReceipt: Codable {
    var schemaVersion = 1
    let scope: MacCloudPublicationScope
    let audio: CloudAudioDescriptor
    let restoredManifest: Data?
}

nonisolated private struct MacEmptySessionArchive: Codable {
    var schemaVersion = 1
    let recordingID: UUID
    let archivedAt: Date
}

/// Capturas próprias são separadas do cache substituível do iCloud. Um refresh
/// vazio nunca remove originais. O diário precede a abertura do microfone.
actor MacLocalRecordingStore {
    private let rootOverride: URL?
    private(set) var recoveryWarning: String?
    init(root: URL? = nil) { rootOverride = root }

    func root() throws -> URL {
        try rootOverride ?? FileManager.default.url(for: .applicationSupportDirectory,
            in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("Prometheus/Captures", isDirectory: true)
    }

    func directory(for id: UUID) throws -> URL {
        try root().appendingPathComponent(id.uuidString.lowercased(), isDirectory: true)
    }

    private static let emptyArchiveName = "empty-session-archived.json"

    /// Só permite dispensar uma captura comprovadamente vazia. Arquivos
    /// desconhecidos, links, histórico ou falhas de leitura mantêm o aviso.
    func canArchiveEmptySession(_ id: UUID) throws -> Bool {
        let base = try root().standardizedFileURL
        let folder = try directory(for: id).standardizedFileURL
        guard try !RecordingDeletionJournal.markerExists(id),
              try base.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false,
              try folder.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey]).isSymbolicLink == false,
              try folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else { return false }
        let files = try FileManager.default.contentsOfDirectory(at: folder,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        let allowed = Set(["capture.json", "audio.m4a", "online-sources.mov", Self.emptyArchiveName])
        for file in files {
            let info = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard allowed.contains(file.lastPathComponent), info.isRegularFile == true,
                  info.isSymbolicLink == false, let bytes = info.fileSize else { return false }
            if ["audio.m4a", "online-sources.mov"].contains(file.lastPathComponent), bytes != 0 { return false }
            if file.lastPathComponent == "capture.json", bytes > 65_536 { return false }
        }
        let data = try Data(contentsOf: folder.appendingPathComponent("capture.json"))
        return try JSONDecoder.prometheusCloudDecoder.decode(MacCaptureDraft.self, from: data).id == id
    }

    func isArchivedEmptySession(_ id: UUID) -> Bool {
        guard (try? canArchiveEmptySession(id)) == true,
              let folder = try? directory(for: id),
              let info = try? folder.appendingPathComponent(Self.emptyArchiveName).resourceValues(forKeys: [.fileSizeKey]),
              let size = info.fileSize, size > 0, size <= 4_096,
              let data = try? Data(contentsOf: folder.appendingPathComponent(Self.emptyArchiveName)),
              let marker = try? JSONDecoder.prometheusCloudDecoder.decode(MacEmptySessionArchive.self, from: data) else { return false }
        return marker.schemaVersion == 1 && marker.recordingID == id && marker.archivedAt.timeIntervalSince1970.isFinite
    }

    func archiveEmptySession(_ id: UUID) throws {
        guard try canArchiveEmptySession(id) else { throw MacCaptureError.invalidAudio }
        let marker = MacEmptySessionArchive(recordingID: id, archivedAt: .now)
        try JSONEncoder.prometheusCloudEncoder.encode(marker)
            .write(to: directory(for: id).appendingPathComponent(Self.emptyArchiveName), options: .atomic)
    }

    func restoreEmptySessionNotice(_ id: UUID) throws {
        guard isArchivedEmptySession(id) else { throw MacCaptureError.invalidAudio }
        try FileManager.default.removeItem(at: directory(for: id).appendingPathComponent(Self.emptyArchiveName))
    }

    func needsUpload(_ envelope: CloudRecordingEnvelope, scope: MacCloudPublicationScope? = nil) throws -> Bool {
        guard let scope else { return true }
        let folder = try directory(for: envelope.id)
        let url = folder.appendingPathComponent("cloud-publication-v1.json")
        // Recibos antigos ou corrompidos não confirmam envio neste destino.
        guard let data = try? Data(contentsOf: url),
              let receipt = try? JSONDecoder.prometheusCloudDecoder.decode(MacCloudUploadReceipt.self, from: data),
              receipt.schemaVersion == 1, receipt.scope == scope, receipt.audio == envelope.audio else { return true }
        let manifest = envelope.state == "restored" ? try Data(contentsOf: folder.appendingPathComponent("restored-transfer-manifest.json")) : nil
        return receipt.restoredManifest != manifest
    }

    func acknowledge(_ envelope: CloudRecordingEnvelope, scope: MacCloudPublicationScope) throws {
        guard try !RecordingDeletionJournal.markerExists(envelope.id) else { throw RecordingDeletionError.deleted }
        let directory = try directory(for: envelope.id)
        let current = try JSONDecoder.prometheusCloudDecoder.decode(CloudRecordingEnvelope.self,
            from: Data(contentsOf: directory.appendingPathComponent("recording.json")))
        guard current.id == envelope.id, current.audio == envelope.audio else { throw MacCaptureError.invalidAudio }
        if let manifest = envelope.restoredTransferData {
            guard current.state == "restored",
                  try Data(contentsOf: directory.appendingPathComponent("restored-transfer-manifest.json")) == manifest else { throw MacCaptureError.invalidAudio }
        }
        let receipt = MacCloudUploadReceipt(scope: scope, audio: envelope.audio, restoredManifest: envelope.restoredTransferData)
        try JSONEncoder.prometheusCloudEncoder.encode(receipt)
            .write(to: directory.appendingPathComponent("cloud-publication-v1.json"), options: .atomic)
    }

    func begin(_ draft: MacCaptureDraft) throws -> URL {
        let directory = try directory(for: draft.id)
        // Não reutiliza UUID/pasta, nem sobrescreve áudio de outra sessão.
        try FileManager.default.createDirectory(at: directory.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        try JSONEncoder.prometheusCloudEncoder.encode(draft)
            .write(to: directory.appendingPathComponent("capture.json"), options: .atomic)
        return directory.appendingPathComponent("audio.m4a")
    }

    func finish(_ draft: MacCaptureDraft) async throws -> MacLocalRecording {
        guard try !RecordingDeletionJournal.markerExists(draft.id) else { throw RecordingDeletionError.deleted }
        if draft.captureMode == .online {
            try await MacOnlineAudioMaterializer.prepareIfNeeded(in: directory(for: draft.id))
        }
        return try finishClosed(draft)
    }

    private func finishClosed(_ draft: MacCaptureDraft) throws -> MacLocalRecording {
        guard try !RecordingDeletionJournal.markerExists(draft.id) else { throw RecordingDeletionError.deleted }
        let directory = try directory(for: draft.id)
        let metadata = directory.appendingPathComponent("recording.json")
        if FileManager.default.fileExists(atPath: metadata.path) {
            let envelope = try JSONDecoder.prometheusCloudDecoder.decode(CloudRecordingEnvelope.self, from: Data(contentsOf: metadata))
            guard envelope.id == draft.id else { throw MacCaptureError.invalidAudio }
            return MacLocalRecording(envelope: envelope, directory: directory)
        }
        let url = directory.appendingPathComponent("audio.m4a")
        let audio = try AVAudioFile(forReading: url)
        let duration = Double(audio.length) / audio.processingFormat.sampleRate
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard duration.isFinite, duration > 0, attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? NSNumber, size.int64Value > 0 else { throw MacCaptureError.invalidAudio }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var digest = SHA256()
        while let data = try handle.read(upToCount: 1_048_576), !data.isEmpty { digest.update(data: data) }
        let checksum = digest.finalize().map { String(format: "%02x", $0) }.joined()
        if let sourceHash = draft.importedSourceHash {
            let receipt = try ExternalAudioImport.manifest(in: directory)
            guard receipt.id == draft.id, receipt.sourceHash == sourceHash,
                  receipt.audioHash == checksum, receipt.audioBytes == size.int64Value else { throw ExternalAudioImportError.changed }
        }
        let descriptor = CloudAudioDescriptor(format: "m4a", totalBytes: size.int64Value, duration: duration,
            checksum: checksum, artifacts: [.init(remoteName: "audio.m4a", checksum: checksum, byteCount: size.int64Value)])
        var envelope = CloudRecordingEnvelope(schemaVersion: CloudRecordingEnvelope.currentSchemaVersion,
            recordingID: draft.id, title: draft.title, createdAt: draft.createdAt, startedAt: draft.createdAt,
            endedAt: draft.importedSourceHash == nil ? .now : draft.createdAt.addingTimeInterval(duration), duration: duration, state: "saved", notes: "", languageIdentifier: draft.languageIdentifier ?? "pt-BR",
            captureSessionID: draft.id, audio: descriptor, transcript: nil, speakers: nil, analysis: nil)
        envelope.originDevice = "mac"
        envelope.timeZoneIdentifier = draft.timeZoneIdentifier
        let requestedAt = draft.importedSourceHash == nil ? draft.createdAt : Date.now
        envelope.macWorkRequest = .init(id: draft.id, requestedAt: requestedAt,
            fallbackAt: requestedAt.addingTimeInterval(1_800),
            profile: UserDefaults.standard.string(forKey: "macRefinementProfile") ?? "quality", schedule: "automatic",
            languageIdentifier: envelope.languageIdentifier)
        // Não modifica/reencoda o original. Só publica o índice após fechar e
        // verificar o arquivo; falhas conservam o diário e o áudio para retry.
        try JSONEncoder.prometheusCloudEncoder.encode(envelope).write(to: metadata, options: .atomic)
        return MacLocalRecording(envelope: envelope, directory: directory)
    }

    func recordings(recoverInterrupted: Bool = false) async throws -> [MacLocalRecording] {
        if recoverInterrupted, let folders = try? FileManager.default.contentsOfDirectory(at: root(), includingPropertiesForKeys: nil) {
            for folder in folders {
                guard let id = UUID(uuidString: folder.lastPathComponent),
                      try !RecordingDeletionJournal.markerExists(id), !isArchivedEmptySession(id),
                      !FileManager.default.fileExists(atPath: folder.appendingPathComponent("recording.json").path),
                      let data = try? Data(contentsOf: folder.appendingPathComponent("capture.json")),
                      let draft = try? JSONDecoder.prometheusCloudDecoder.decode(MacCaptureDraft.self, from: data),
                      draft.id == id, draft.captureMode == .online else { continue }
                _ = try? await finish(draft)
            }
        }
        return try closedRecordings(recoverInterrupted: recoverInterrupted)
    }

    func importAudio(_ prepared: PreparedExternalAudio, title: String, date: Date,
                     known: [CloudRecordingEnvelope] = []) async throws -> UUID {
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, title.count <= 512,
              date.timeIntervalSince1970.isFinite else { throw ExternalAudioImportError.invalid }
        func existing() throws -> UUID? {
            let local = try closedRecordings()
            if let match = (local.map(\.envelope) + known).first(where: { $0.audio.checksum == prepared.manifest.audioHash }) { return match.id }
            return local.first { (try? ExternalAudioImport.manifest(in: $0.directory).sourceHash) == prepared.manifest.sourceHash }?.envelope.id
        }
        if let id = try existing() { return id }
        let directory = try await ExternalAudioImport.publish(prepared, beneath: root())
        var committed = false
        defer { if !committed { try? ExternalAudioImport.discardUncommitted(prepared, beneath: root()) } }
        try Task.checkCancellation()
        if let id = try existing() { committed = id == prepared.id; return id }
        guard try !RecordingDeletionJournal.markerExists(prepared.id) else { throw RecordingDeletionError.deleted }
        let draft = MacCaptureDraft(id: prepared.id, createdAt: date, title: title,
            languageIdentifier: UserDefaults.standard.string(forKey: "macCaptureLanguage") ?? "pt-BR",
            timeZoneIdentifier: TimeZone.current.identifier, importedSourceHash: prepared.manifest.sourceHash)
        try JSONEncoder.prometheusCloudEncoder.encode(draft).write(to: directory.appendingPathComponent("capture.json"), options: .atomic)
        let id = try finishClosed(draft).envelope.id
        committed = true
        return id
    }

    func closedRecordings(recoverInterrupted: Bool = false) throws -> [MacLocalRecording] {
        let root = try root()
        guard FileManager.default.fileExists(atPath: root.path) else { return [] }
        let directories = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        var result: [MacLocalRecording] = []
        var unreadable = 0
        for directory in directories {
            guard let id = UUID(uuidString: directory.lastPathComponent),
                  (try? FileManager.default.attributesOfItem(atPath: directory.path)[.type] as? FileAttributeType) == .typeDirectory,
                  try !RecordingDeletionJournal.markerExists(id), !isArchivedEmptySession(id) else { continue }
            let metadata = directory.appendingPathComponent("recording.json")
            // Uma restauração só fica visível depois da publicação atômica do lote.
            let pending = directory.appendingPathComponent("restore-batch.txt")
            if FileManager.default.fileExists(atPath: pending.path) {
                guard let info = try? pending.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey]),
                      info.isRegularFile == true, info.isSymbolicLink == false, (info.fileSize ?? .max) <= 40,
                      let data = try? Data(contentsOf: pending), data.count <= 40,
                      let name = String(data: data, encoding: .utf8), let batch = UUID(uuidString: name) else { continue }
                let commitRoot = root.appendingPathComponent(".restore-committed", isDirectory: true)
                let commitURL = commitRoot.appendingPathComponent("\(batch.uuidString.lowercased()).json")
                guard (try? commitRoot.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
                      let info = try? commitURL.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey]),
                      info.isRegularFile == true, info.isSymbolicLink == false, (info.fileSize ?? .max) <= 4_096,
                      let committed = try? Data(contentsOf: commitURL),
                      let ids = try? JSONDecoder().decode([UUID].self, from: committed), ids.contains(id) else { continue }
            }
            if FileManager.default.fileExists(atPath: metadata.path) {
                do {
                    let envelope = try JSONDecoder.prometheusCloudDecoder.decode(CloudRecordingEnvelope.self, from: Data(contentsOf: metadata))
                    guard envelope.id == id, envelope.schemaVersion == CloudRecordingEnvelope.currentSchemaVersion,
                          envelope.duration.isFinite, envelope.duration > 0,
                          envelope.audio.format == "m4a", envelope.audio.artifacts.count == 1,
                          envelope.audio.artifacts.first?.remoteName == "audio.m4a" else { throw MacCaptureError.invalidAudio }
                    result.append(.init(envelope: envelope, directory: directory))
                } catch { unreadable += 1 }
            } else if recoverInterrupted,
                      let data = try? Data(contentsOf: directory.appendingPathComponent("capture.json")),
                      let draft = try? JSONDecoder.prometheusCloudDecoder.decode(MacCaptureDraft.self, from: data), draft.id == id {
                // Alguns M4A interrompidos não são decodificáveis. Nunca os
                // apaga nem anuncia recuperação de um arquivo inválido.
                if let recovered = try? finishClosed(draft) { result.append(recovered) }
                else { unreadable += 1 }
            }
        }
        if unreadable > 0 {
            recoveryWarning = "Há \(unreadable) sessão(ões) que não puderam ser recuperadas. Os arquivos foram preservados na pasta Captures deste Mac."
        } else if recoverInterrupted { recoveryWarning = nil }
        return result.sorted { $0.envelope.createdAt > $1.envelope.createdAt }
    }
}
