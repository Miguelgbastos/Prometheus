import CloudKit
import Foundation
import Observation
import CryptoKit
import Security

/// Bloqueia novas operações de nuvem. Operações já encaminhadas ao CloudKit
/// podem concluir; pausar não apaga dados nem desfaz transferências iniciadas.
nonisolated final class MacCloudSyncGate: @unchecked Sendable {
    private let lock = NSLock()
    private var enabled: Bool
    init(enabled: Bool) { self.enabled = enabled }
    func set(_ value: Bool) { lock.lock(); defer { lock.unlock() }; enabled = value }
    func check() throws { lock.lock(); defer { lock.unlock() }; if !enabled { throw MacSyncError.paused } }
}

nonisolated enum MacSyncError: LocalizedError {
    case paused
    var errorDescription: String? { "Sincronização pausada neste Mac. Reative nos Ajustes para transferir dados pelo iCloud." }
}

nonisolated struct MacGatedCloudTransport: MacCloudTransport {
    let base: any MacCloudTransport
    let gate: MacCloudSyncGate
    func exchangeMeetingMetadata(_ id: UUID, local: MeetingMetadataValues, state: MeetingMetadataState?, baseline: MeetingMetadataValues) async throws -> MeetingMetadataExchange? {
        try gate.check(); return try await base.exchangeMeetingMetadata(id, local: local, state: state, baseline: baseline)
    }
    func delete(_ entry: RecordingDeletionEntry) async throws { try gate.check(); try await base.delete(entry) }
    func list() async throws -> [CloudRecordingEnvelope] { try gate.check(); return try await base.list() }
    func librarySnapshot() async throws -> MacRemoteLibrarySnapshot { try gate.check(); return try await base.librarySnapshot() }
    func importOriginalAudio(for envelope: CloudRecordingEnvelope) async throws -> URL { try gate.check(); return try await base.importOriginalAudio(for: envelope) }
    func existingAudioDirectory(for envelope: CloudRecordingEnvelope) async throws -> URL? { try await base.existingAudioDirectory(for: envelope) }
    func save(refinement: CloudMacRefinement) async throws { try gate.check(); try await base.save(refinement: refinement) }
    func refinement(for id: UUID) async throws -> CloudMacRefinement? { try gate.check(); return try await base.refinement(for: id) }
    func save(speakerEdits: CloudMacSpeakerEdits) async throws { try gate.check(); try await base.save(speakerEdits: speakerEdits) }
    func save(transcription: CloudMacTranscription) async throws { try gate.check(); try await base.save(transcription: transcription) }
    func uploadCapture(_ envelope: CloudRecordingEnvelope, directory: URL) async throws { try gate.check(); try await base.uploadCapture(envelope, directory: directory) }
    func publicationScope() async throws -> MacCloudPublicationScope { try gate.check(); return try await base.publicationScope() }
    func isCapturePublished(_ envelope: CloudRecordingEnvelope) async throws -> Bool { try gate.check(); return try await base.isCapturePublished(envelope) }
}

enum MacCloudRecordingState: Sendable, Equatable {
    case available
    case importing
    case imported(URL)
    case failed(String)
}

struct MacCloudRecording: Identifiable, Sendable {
    let envelope: CloudRecordingEnvelope
    var state: MacCloudRecordingState

    var id: UUID { envelope.recordingID }
}

enum CloudRecordingImportError: LocalizedError {
    case unsupportedSchema(Int)
    case malformedEnvelope
    case missingAsset(String)
    case malformedAssetPath(String)
    case assetCopyFailed(String)

    var errorDescription: String? {
        switch self {
        case let .unsupportedSchema(version):
            "Esta reunião usa uma versão de sincronização ainda não suportada (\(version))."
        case .malformedEnvelope:
            "Os metadados desta reunião no iCloud não são válidos."
        case let .missingAsset(name):
            "O arquivo sincronizado \(name) não está disponível no iCloud."
        case let .malformedAssetPath(name):
            "O nome do arquivo sincronizado não é seguro: \(name)."
        case let .assetCopyFailed(name):
            "Não foi possível preservar a cópia local de \(name)."
        }
    }
}

nonisolated protocol MacCloudTransport: Sendable {
    func exchangeMeetingMetadata(_ id: UUID, local: MeetingMetadataValues, state: MeetingMetadataState?, baseline: MeetingMetadataValues) async throws -> MeetingMetadataExchange?
    func delete(_ entry: RecordingDeletionEntry) async throws
    func list() async throws -> [CloudRecordingEnvelope]
    func librarySnapshot() async throws -> MacRemoteLibrarySnapshot
    func importOriginalAudio(for envelope: CloudRecordingEnvelope) async throws -> URL
    func existingAudioDirectory(for envelope: CloudRecordingEnvelope) async throws -> URL?
    func save(refinement: CloudMacRefinement) async throws
    func refinement(for recordingID: UUID) async throws -> CloudMacRefinement?
    func save(speakerEdits: CloudMacSpeakerEdits) async throws
    func save(transcription: CloudMacTranscription) async throws
    func publicationScope() async throws -> MacCloudPublicationScope
    func isCapturePublished(_ envelope: CloudRecordingEnvelope) async throws -> Bool
    func uploadCapture(_ envelope: CloudRecordingEnvelope, directory: URL) async throws
}

nonisolated struct MacRemoteLibrarySnapshot: Sendable {
    var envelopes: [CloudRecordingEnvelope]
    var deletedIDs: Set<UUID> = []
}

extension MacCloudTransport {
    func publicationScope() async throws -> MacCloudPublicationScope { throw URLError(.notConnectedToInternet) }
    func isCapturePublished(_ envelope: CloudRecordingEnvelope) async throws -> Bool { false }
    func exchangeMeetingMetadata(_ id: UUID, local: MeetingMetadataValues, state: MeetingMetadataState?, baseline: MeetingMetadataValues) async throws -> MeetingMetadataExchange? { nil }
    func uploadCapture(_ envelope: CloudRecordingEnvelope, directory: URL) async throws {
        throw URLError(.notConnectedToInternet)
    }
    func librarySnapshot() async throws -> MacRemoteLibrarySnapshot {
        MacRemoteLibrarySnapshot(envelopes: try await list())
    }
}

actor CloudRecordingImporter: MacCloudTransport {
    private let meetingMetadata: CloudMeetingMetadataStore
    private let container: CKContainer
    static let containerIdentifier = "iCloud.com.miguelbastos.prometheus.sync"
    private static let libraryRecordID = CKRecord.ID(recordName: "prometheus-library-v1")
    private let database: CKDatabase
    private let fileManager: FileManager
    private let deletion: CloudRecordingDeletionTransport

    init(
        container: CKContainer = CKContainer(identifier: "iCloud.com.miguelbastos.prometheus.sync"),
        fileManager: FileManager = .default
    ) {
        self.container = container
        database = container.privateCloudDatabase
        deletion = CloudRecordingDeletionTransport(database: database)
        meetingMetadata = CloudMeetingMetadataStore(database: database)
        self.fileManager = fileManager
    }

    func publicationScope() async throws -> MacCloudPublicationScope {
        guard let task = SecTaskCreateFromSelf(nil),
              let environment = SecTaskCopyValueForEntitlement(task, "com.apple.developer.icloud-container-environment" as CFString, nil) as? String,
              ["Development", "Production"].contains(environment),
              let identifier = container.containerIdentifier else { throw CKError(.notAuthenticated) }
        let user = try await container.userRecordID()
        let hash = SHA256.hash(data: Data(user.recordName.utf8)).map { String(format: "%02x", $0) }.joined()
        return .init(container: identifier, environment: environment, accountHash: hash)
    }

    func isCapturePublished(_ envelope: CloudRecordingEnvelope) async throws -> Bool {
        try await CloudRecordingPublicationVerifier(database: database).isPublished(envelope)
    }

    func list() async throws -> [CloudRecordingEnvelope] {
        try await librarySnapshot().envelopes
    }

    func exchangeMeetingMetadata(_ id: UUID, local: MeetingMetadataValues, state: MeetingMetadataState?, baseline: MeetingMetadataValues) async throws -> MeetingMetadataExchange? {
        try await meetingMetadata.exchange(recordingID: id, local: local, state: state, initialBaseline: baseline)
    }

    func delete(_ entry: RecordingDeletionEntry) async throws { try await deletion.delete(entry) }

    /// Mesmo contrato/IDs do iPhone. Só publica o pai depois de validar e
    /// enviar todos os assets. CAS impede substituir uma lápide terminal.
    func uploadCapture(_ envelope: CloudRecordingEnvelope, directory: URL) async throws {
        guard envelope.originDevice == "mac", (envelope.schemaVersion == CloudRecordingEnvelope.currentSchemaVersion && envelope.restoredTransferData == nil || envelope.restoredTransferManifest != nil),
              envelope.transcript == nil, envelope.analysis == nil, (envelope.speakers ?? []).isEmpty,
              envelope.duration.isFinite, envelope.duration > 0, envelope.duration <= 604_800,
              envelope.createdAt.timeIntervalSince1970.isFinite, envelope.title.count <= 512, envelope.notes.count <= 100_000,
              envelope.captureSessionID != nil, envelope.audio.format == "m4a", envelope.audio.duration == envelope.duration,
              envelope.audio.totalBytes <= 4 * 1_024 * 1_024 * 1_024, envelope.audio.artifacts.count == 1,
              envelope.audio.artifacts.first?.remoteName == "audio.m4a",
              envelope.audio.checksum == envelope.audio.artifacts.first?.checksum,
              envelope.audio.checksum?.count == 64 else { throw CloudRecordingImportError.malformedEnvelope }
        try MacAudioArtifactStore.validate(envelope.audio)
        let parentID = CloudRecordingDeletionTransport.parentID(envelope.id)
        let parent = try await existingOrNewRecord(type: "PrometheusRecording", id: parentID)
        guard parent["deletedAt"] == nil else { throw RecordingDeletionError.deleted }
        if let data = parent["envelope"] as? Data {
            let previous = try JSONDecoder.prometheusCloudDecoder.decode(CloudRecordingEnvelope.self, from: data)
            guard previous.id == envelope.id, previous.originDevice == "mac", previous.audio == envelope.audio,
                  previous.restoredTransferData == envelope.restoredTransferData else {
                throw CloudRecordingImportError.malformedEnvelope
            }
        }
        let files = MacAudioArtifactStore(directory: directory)
        let artifacts = envelope.restoredTransferManifest?.artifacts ?? envelope.audio.artifacts
        for artifact in artifacts {
            try Task.checkCancellation()
            guard try !RecordingDeletionJournal.markerExists(envelope.id), try files.matches(artifact) else {
                throw MacAudioImportError.integrityMismatch
            }
            let record = try await existingOrNewRecord(type: "PrometheusAudioArtifact",
                id: CloudRecordingDeletionTransport.artifactID(envelope.id, name: artifact.remoteName))
            if record["audio"] as? CKAsset != nil {
                guard record["checksum"] as? String == artifact.checksum,
                      (record["byteCount"] as? NSNumber)?.int64Value == artifact.byteCount else {
                    throw MacAudioImportError.integrityMismatch
                }
                continue
            }
            record["recording"] = CKRecord.Reference(recordID: parentID, action: .none)
            record["remoteName"] = artifact.remoteName as NSString
            record["checksum"] = artifact.checksum as NSString?
            record["byteCount"] = artifact.byteCount as NSNumber
            record["audio"] = CKAsset(fileURL: directory.appendingPathComponent(artifact.remoteName))
            try await deletion.saveChild(record, recordingID: envelope.id, allowMissingParent: true)
        }
        try await deletion.requireLive(envelope.id, allowMissing: true)
        guard try !RecordingDeletionJournal.markerExists(envelope.id) else { throw RecordingDeletionError.deleted }
        if parent["envelope"] == nil {
            parent["schemaVersion"] = envelope.schemaVersion as NSNumber
            parent["updatedAt"] = Date() as NSDate
            parent["envelope"] = try JSONEncoder.prometheusCloudEncoder.encode(envelope) as NSData
            try await deletion.saveUnchanged(parent)
        }
        for _ in 0..<5 {
            let catalog = try await existingOrNewRecord(type: "PrometheusLibrary", id: Self.libraryRecordID)
            let names = (catalog["recordingIDs"] as? [String]) ?? []
            if names.contains(parentID.recordName) { return }
            catalog["recordingIDs"] = (names + [parentID.recordName]) as NSArray
            catalog["updatedAt"] = Date() as NSDate
            do { try await deletion.saveUnchanged(catalog); return }
            catch let error as CKError where error.code == .serverRecordChanged { continue }
        }
        throw RecordingDeletionError.conflict
    }

    func librarySnapshot() async throws -> MacRemoteLibrarySnapshot {
        let catalog: CKRecord
        do {
            catalog = try await database.record(for: Self.libraryRecordID)
        } catch let error as CKError where error.code == .unknownItem {
            // Um banco privado recém-criado ainda não tem catálogo até o primeiro
            // envio do iPhone. Isso é uma biblioteca vazia, não um erro.
            return MacRemoteLibrarySnapshot(envelopes: [])
        }

        let recordNames = (catalog["recordingIDs"] as? [String])
            ?? (catalog["recordingIDs"] as? [NSString])?.map(String.init)
            ?? []
        var envelopes: [CloudRecordingEnvelope] = []
        var deletedIDs = Set<UUID>()
        for recordName in recordNames {
            let record: CKRecord
            do {
                record = try await database.record(for: CKRecord.ID(recordName: recordName))
            } catch let error as CKError where error.code == .unknownItem {
                // Um item removido em outra versão não invalida a biblioteca.
                continue
            }
            if record["deletedAt"] as? Date != nil {
                guard recordName.hasPrefix("recording-"),
                      let id = UUID(uuidString: String(recordName.dropFirst("recording-".count))) else {
                    throw CloudRecordingImportError.malformedEnvelope
                }
                deletedIDs.insert(id)
                continue
            }
            guard let data = record["envelope"] as? Data else { continue }
            let envelope = try JSONDecoder.prometheusCloudDecoder.decode(CloudRecordingEnvelope.self, from: data)
            guard (1...CloudRecordingEnvelope.currentSchemaVersion).contains(envelope.schemaVersion) || envelope.restoredTransferManifest != nil else {
                throw CloudRecordingImportError.unsupportedSchema(envelope.schemaVersion)
            }
            envelopes.append(envelope)
        }
        return MacRemoteLibrarySnapshot(envelopes: envelopes.sorted { $0.createdAt > $1.createdAt }, deletedIDs: deletedIDs)
    }

    func importOriginalAudio(for envelope: CloudRecordingEnvelope) async throws -> URL {
        try await deletion.requireLive(envelope.recordingID)
        try MacAudioArtifactStore.validate(envelope.audio)
        let directory = try importedDirectory(for: envelope.recordingID)
        let store = MacAudioArtifactStore(directory: directory)
        for artifact in envelope.audio.artifacts {
            try Task.checkCancellation()
            if try store.matches(artifact) { continue }

            let recordID = CKRecord.ID(
                recordName: "artifact-\(envelope.recordingID.uuidString.lowercased())-\(stableIdentifier(for: artifact.remoteName))"
            )
            let record = try await database.record(for: recordID)
            guard let asset = record["audio"] as? CKAsset, let source = asset.fileURL else {
                throw CloudRecordingImportError.missingAsset(artifact.remoteName)
            }
            try store.install(from: source, artifact: artifact)
            try await deletion.requireLive(envelope.recordingID)
        }
        return directory
    }

    /// Reconhece somente cópias completas já baixadas. Essa consulta usa o
    /// disco local e permite retomar a reprodução depois de reabrir o app.
    func existingAudioDirectory(for envelope: CloudRecordingEnvelope) throws -> URL? {
        guard !envelope.audio.artifacts.isEmpty else { return nil }
        guard (try? MacAudioArtifactStore.validate(envelope.audio)) != nil else { return nil }
        let directory = try importedDirectory(for: envelope.recordingID)
        let store = MacAudioArtifactStore(directory: directory)
        for artifact in envelope.audio.artifacts {
            do { guard try store.matches(artifact) else { return nil } }
            catch is CancellationError { throw CancellationError() }
            catch { return nil }
        }
        return directory
    }

    /// Publica somente o resultado estruturado. O áudio não é tocado neste
    /// caminho e o iPhone confere o `sourceTranscriptID` antes de aceitá-lo.
    func save(refinement: CloudMacRefinement) async throws {
        let recordID = CKRecord.ID(recordName: "refinement-\(refinement.recordingID.uuidString.lowercased())")
        let record = try await existingOrNewRecord(type: "PrometheusMacRefinement", id: recordID)
        record["recordingID"] = refinement.recordingID.uuidString as NSString
        record["sourceTranscriptID"] = refinement.sourceTranscriptID.uuidString as NSString
        record["updatedAt"] = refinement.createdAt as NSDate
        record["payload"] = try JSONEncoder.prometheusCloudEncoder.encode(refinement) as NSData
        try await deletion.saveChild(record, recordingID: refinement.recordingID)
    }

    /// Recupera o último resultado do Mac salvo para esta reunião. A chave do
    /// registro é determinística: uma nova geração substitui apenas a versão
    /// anterior da mesma reunião, sem alterar o áudio ou a transcrição.
    func refinement(for recordingID: UUID) async throws -> CloudMacRefinement? {
        let recordID = CKRecord.ID(recordName: "refinement-\(recordingID.uuidString.lowercased())")
        do {
            let record = try await database.record(for: recordID)
            guard let payload = record["payload"] as? Data else { return nil }
            let refinement = try JSONDecoder.prometheusCloudDecoder.decode(CloudMacRefinement.self, from: payload)
            return refinement.schemaVersion <= CloudMacRefinement.currentSchemaVersion ? refinement : nil
        } catch let error as CKError where error.code == .unknownItem {
            return nil
        }
    }

    /// Publica apenas nomes de grupos já existentes. A transcrição, seus
    /// timestamps e a atribuição de falas ficam intactos.
    func save(speakerEdits: CloudMacSpeakerEdits) async throws {
        let recordID = CKRecord.ID(recordName: "speaker-edits-\(speakerEdits.recordingID.uuidString.lowercased())")
        let record = try await existingOrNewRecord(type: "PrometheusMacSpeakerEdits", id: recordID)
        record["recordingID"] = speakerEdits.recordingID.uuidString as NSString
        record["sourceTranscriptID"] = speakerEdits.sourceTranscriptID.uuidString as NSString
        record["updatedAt"] = speakerEdits.createdAt as NSDate
        record["payload"] = try JSONEncoder.prometheusCloudEncoder.encode(speakerEdits) as NSData
        try await deletion.saveChild(record, recordingID: speakerEdits.recordingID)
    }

    private func importedDirectory(for recordingID: UUID) throws -> URL {
        let root = try fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let directory = root
            .appendingPathComponent("Prometheus", isDirectory: true)
            .appendingPathComponent("Imported", isDirectory: true)
            .appendingPathComponent(recordingID.uuidString.lowercased(), isDirectory: true)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// O texto longo é um asset, não um campo Data limitado do registro.
    /// A URL temporária permanece válida até a conclusão do save do CloudKit.
    func save(transcription: CloudMacTranscription) async throws {
        let data = try JSONEncoder.prometheusCloudEncoder.encode(transcription)
        guard data.count <= CloudMacTranscription.maximumPayloadBytes else {
            throw CloudRecordingImportError.malformedEnvelope
        }
        let staging = fileManager.temporaryDirectory.appendingPathComponent("mac-transcript-\(UUID()).json")
        try data.write(to: staging, options: .atomic)
        defer { try? fileManager.removeItem(at: staging) }
        let recordID = CKRecord.ID(recordName: "mac-transcription-\(transcription.recordingID.uuidString.lowercased())")
        let record = try await existingOrNewRecord(type: "PrometheusMacTranscription", id: recordID)
        record["recordingID"] = transcription.recordingID.uuidString as NSString
        record["versionID"] = transcription.revisionID.uuidString as NSString
        record["updatedAt"] = transcription.createdAt as NSDate
        record["transcription"] = CKAsset(fileURL: staging)
        try await deletion.saveChild(record, recordingID: transcription.recordingID)
    }

    private func existingOrNewRecord(type: CKRecord.RecordType, id: CKRecord.ID) async throws -> CKRecord {
        do {
            return try await database.record(for: id)
        } catch let error as CKError where error.code == .unknownItem {
            return CKRecord(recordType: type, recordID: id)
        }
    }

    private func stableIdentifier(for remoteName: String) -> String {
        let hex = remoteName.utf8.map { String(format: "%02x", $0) }.joined()
        return hex.isEmpty ? "audio" : hex
    }
}

#if DEBUG
/// Falhas de rede determinísticas para validar a janela real sem desconectar
/// o Mac. Só a descoberta de áudio já baixado é encaminhada ao disco local.
nonisolated struct OfflineValidationTransport: MacCloudTransport {
    private let localFiles = CloudRecordingImporter()
    func delete(_ entry: RecordingDeletionEntry) throws { throw URLError(.notConnectedToInternet) }
    func list() throws -> [CloudRecordingEnvelope] { throw URLError(.notConnectedToInternet) }
    func importOriginalAudio(for envelope: CloudRecordingEnvelope) throws -> URL { throw URLError(.notConnectedToInternet) }
    func existingAudioDirectory(for envelope: CloudRecordingEnvelope) async throws -> URL? {
        try await localFiles.existingAudioDirectory(for: envelope)
    }
    func save(refinement: CloudMacRefinement) throws { throw URLError(.notConnectedToInternet) }
    func refinement(for recordingID: UUID) throws -> CloudMacRefinement? { throw URLError(.notConnectedToInternet) }
    func save(speakerEdits: CloudMacSpeakerEdits) throws { throw URLError(.notConnectedToInternet) }
    func save(transcription: CloudMacTranscription) throws { throw URLError(.notConnectedToInternet) }
}
#endif

@MainActor
@Observable
final class CloudLibraryViewModel {
    private let syncGate: MacCloudSyncGate
    private(set) var syncEnabled: Bool
    func setSyncEnabled(_ enabled: Bool, persist: Bool = true) {
        syncGate.set(enabled)
        syncEnabled = enabled
        if persist { UserDefaults.standard.set(enabled, forKey: "macCloudSyncEnabled") }
        if !enabled { syncWarning = nil }
    }
    private(set) var localMetadata = [UUID: MacMeetingMetadata]()
    private(set) var metadataStates = [UUID: MeetingMetadataState]()
    private(set) var metadataErrors = [UUID: String]()
    private var exchangingMetadataIDs = Set<UUID>()
    private var invalidMetadataStateIDs = Set<UUID>()
    private(set) var readingSelections = [UUID: MacReadingSelection]()

    func chooseReading(_ selection: MacReadingSelection?, recordingID: UUID, checkpoint: MacTranscriptionCheckpoint?) async throws {
        guard let current = recordings.first(where: { $0.id == recordingID }), !deletedRecordingIDs.contains(recordingID) else {
            throw RecordingDeletionError.deleted
        }
        let versions = MacReadingPolicy.versions(envelope: current.envelope, checkpoint: checkpoint, refinement: refinement(for: recordingID))
        guard selection == nil || versions.contains(where: { $0.selection == selection }) else { throw MacLibraryCacheError.transcriptChanged }
        try await cache.saveReadingSelection(selection, recordingID: recordingID)
        guard !deletedRecordingIDs.contains(recordingID) else { return }
        readingSelections[recordingID] = selection
    }

    func presentationEnvelope(for envelope: CloudRecordingEnvelope) -> CloudRecordingEnvelope {
        guard let metadata = localMetadata[envelope.id] else { return envelope }
        var presentation = envelope
        presentation.title = metadata.title
        presentation.notes = metadata.notes
        return presentation
    }

    func saveMetadata(_ metadata: MacMeetingMetadata, recordingID: UUID, editorBaseline: MacMeetingMetadata) async throws {
        guard metadata.isValid, recordings.contains(where: { $0.id == recordingID }),
              !deletedRecordingIDs.contains(recordingID) else { throw RecordingDeletionError.deleted }
        let previous = localMetadata[recordingID]
        let committed = try await cache.saveEditedMetadata(metadata, recordingID: recordingID, baseline: editorBaseline)
        guard !deletedRecordingIDs.contains(recordingID) else { return }
        if localMetadata[recordingID] == previous { localMetadata[recordingID] = committed }
        Task { await syncMeetingMetadata(recordingID) }
    }

    func syncMeetingMetadata(_ id: UUID) async {
        guard syncEnabled, !captureIsActive(), !deletedRecordingIDs.contains(id), !invalidMetadataStateIDs.contains(id),
              let current = recordings.first(where: { $0.id == id }), exchangingMetadataIDs.insert(id).inserted else { return }
        defer { exchangingMetadataIDs.remove(id) }
        let state = metadataStates[id]
        let original = MeetingMetadataValues(title: current.envelope.title, notes: current.envelope.notes)
        let display = presentationEnvelope(for: current.envelope)
        let sent = MeetingMetadataValues(title: display.title, notes: display.notes)
        do {
            guard let exchange = try await importer.exchangeMeetingMetadata(id, local: sent, state: state, baseline: original),
                  !deletedRecordingIDs.contains(id), metadataStates[id] == state,
                  let latest = recordings.first(where: { $0.id == id }) else { return }
            let now = presentationEnvelope(for: latest.envelope)
            let applied = MacMeetingMetadata(title: now.title == sent.title ? exchange.local.title : now.title,
                notes: now.notes == sent.notes ? exchange.local.notes : now.notes)
            let committed = try await cache.saveSyncedMetadata(applied, state: exchange.state, recordingID: id,
                expectedLocal: .init(title: now.title, notes: now.notes), expectedState: state)
            guard !deletedRecordingIDs.contains(id) else { return }
            // Uma edição feita enquanto o cache gravava também é preservada.
            if localMetadata[id] == nil || (localMetadata[id]?.title == now.title && localMetadata[id]?.notes == now.notes) {
                localMetadata[id] = committed
            }
            metadataStates[id] = exchange.state
            metadataErrors[id] = nil
        } catch { metadataErrors[id] = "Edição salva neste Mac. Sincronização pendente: \(error.localizedDescription)" }
    }

    func resolveMeetingMetadata(_ field: MeetingMetadataField, keepLocal: Bool, expectedRemoteVersion: UUID, recordingID: UUID) async throws {
        guard !deletedRecordingIDs.contains(recordingID), let current = recordings.first(where: { $0.id == recordingID }),
              var state = metadataStates[recordingID] else { throw MeetingMetadataError.invalid }
        let previousState = state
        guard state.isValid, state.conflicts[field.rawValue]?.remoteVersion == expectedRemoteVersion else { throw MeetingMetadataError.conflict }
        let value = presentationEnvelope(for: current.envelope)
        var local = MeetingMetadataValues(title: value.title, notes: value.notes)
        state.resolve(field, keepLocal: keepLocal, local: &local)
        let applied = MacMeetingMetadata(title: local.title, notes: local.notes)
        let committed = try await cache.saveSyncedMetadata(applied, state: state, recordingID: recordingID,
            expectedLocal: .init(title: value.title, notes: value.notes), expectedState: previousState)
        guard !deletedRecordingIDs.contains(recordingID) else { return }
        if localMetadata[recordingID] == nil || (localMetadata[recordingID]?.title == value.title && localMetadata[recordingID]?.notes == value.notes) {
            localMetadata[recordingID] = committed
        }
        metadataStates[recordingID] = state
        Task { await syncMeetingMetadata(recordingID) }
    }
    @ObservationIgnored var captureIsActive: () -> Bool = { false }
    private(set) var pendingCaptureIDs = Set<UUID>()
    private var isPublishingCaptures = false
    private var capturePublicationScope: MacCloudPublicationScope?
    private var confirmedCaptureIDs = Set<UUID>()
    private(set) var captureUploadMessages = [UUID: String]()
    let localRecordingStore: MacLocalRecordingStore
    private var localCapturesEnabled = false
    private(set) var isCaptureLibraryReady = false
    private(set) var captureRecoveryWarning: String?
    private(set) var localRecordingIDs = Set<UUID>()
    private let importer: any MacCloudTransport
    private let cache: MacLibraryCache
    private let transcriptionDelivery: MacTranscriptionDelivery
    private let deletionJournal: RecordingDeletionJournal
    private let deletionPurger: MacRecordingDeletionPurger
    private(set) var deletedRecordingIDs = Set<UUID>()
    private(set) var pendingDeletionCount = 0
    private(set) var deletingRecordingIDs = Set<UUID>()
    private var isPublishingDeletions = false
    @ObservationIgnored private var lastDeletionSweep = [UUID: Date]()
    @ObservationIgnored private let deletionSweepDate: () -> Date
    private var publishingTranscriptions = Set<UUID>()
    private(set) var transcriptionDeliveryMessages = [UUID: String]()
    private var transcriptionDeliveryRevisions = [UUID: UUID]()
    private var transcriptionDeliveryVersions = [UUID: CloudMacTranscription]()
    private let refinementEngine = MacRefinementEngine()
    private var didRestoreCache = false
    private var uploadingRecordingIDs = Set<UUID>()

    private(set) var recordings: [MacCloudRecording] = []
    private(set) var isRefreshing = false
    private(set) var errorMessage: String?
    private(set) var lastRefresh: Date?
    private(set) var syncWarning: String?
    private(set) var localStorageWarning: String?
    private(set) var pendingRefinementIDs = Set<UUID>()
    private(set) var refinements = [UUID: CloudMacRefinement]()
    private(set) var refiningRecordingID: UUID?
    private(set) var refinementErrorByRecording = [UUID: String]()
    private(set) var savingSpeakerEditsRecordingID: UUID?
    private(set) var speakerEditErrorByRecording = [UUID: String]()

    init(importer: any MacCloudTransport = CloudRecordingImporter(), cache: MacLibraryCache = MacLibraryCache(),
         transcriptionDelivery: MacTranscriptionDelivery = MacTranscriptionDelivery(),
         deletionJournal: RecordingDeletionJournal = RecordingDeletionJournal(),
         deletionPurger: MacRecordingDeletionPurger = MacRecordingDeletionPurger(),
         localRecordingStore: MacLocalRecordingStore = MacLocalRecordingStore(), syncEnabled: Bool = true,
         deletionSweepDate: @escaping () -> Date = { Date() }) {
        let gate = MacCloudSyncGate(enabled: syncEnabled)
        self.syncGate = gate
        self.syncEnabled = syncEnabled
        self.importer = MacGatedCloudTransport(base: importer, gate: gate)
        self.cache = cache
        self.transcriptionDelivery = transcriptionDelivery
        self.deletionJournal = deletionJournal
        self.deletionPurger = deletionPurger
        self.localRecordingStore = localRecordingStore
        self.deletionSweepDate = deletionSweepDate
    }

    func enableLocalRecordings() async {
        guard !localCapturesEnabled else { return }
        localCapturesEnabled = true
        await restoreCacheIfNeeded()
        await reloadLocalRecordings(recoverInterrupted: true)
        isCaptureLibraryReady = true
    }

    func reloadLocalRecordings(recoverInterrupted: Bool = false) async {
        guard localCapturesEnabled else { return }
        do {
            let local = try await localRecordingStore.recordings(recoverInterrupted: recoverInterrupted)
            localRecordingIDs = Set(local.map { $0.envelope.id }).subtracting(deletedRecordingIDs)
            for capture in local where !deletedRecordingIDs.contains(capture.envelope.id) {
                let pending = try await localRecordingStore.needsUpload(capture.envelope, scope: capturePublicationScope) || !confirmedCaptureIDs.contains(capture.envelope.id)
                if pending { pendingCaptureIDs.insert(capture.envelope.id) }
                else { pendingCaptureIDs.remove(capture.envelope.id) }
                if captureUploadMessages[capture.envelope.id] == nil {
                    captureUploadMessages[capture.envelope.id] = pending ? "Aguardando envio ao iPhone" : "Sincronizado com o iCloud"
                }
            }
            recordings.removeAll { localRecordingIDs.contains($0.id) }
            recordings.append(contentsOf: local.filter { !deletedRecordingIDs.contains($0.envelope.id) }.map {
                MacCloudRecording(envelope: $0.envelope, state: .imported($0.directory))
            })
            recordings.sort { $0.envelope.createdAt > $1.envelope.createdAt }
            captureRecoveryWarning = await localRecordingStore.recoveryWarning
        } catch { localStorageWarning = "Uma gravação local não pôde ser lida. Os arquivos foram preservados neste Mac." }
    }

    func publishLocalRecordings() async {
        guard syncEnabled, localCapturesEnabled, !isPublishingCaptures, !captureIsActive() else { return }
        isPublishingCaptures = true
        defer { isPublishingCaptures = false }
        do {
            let scope = try await importer.publicationScope()
            if capturePublicationScope != scope { confirmedCaptureIDs.removeAll() }
            capturePublicationScope = scope
            for capture in try await localRecordingStore.recordings() {
                guard syncEnabled, !captureIsActive() else { return }
                // Envio atual aceita capturas sem resultados; não publicar uma
                // restauração incompleta na nuvem nem descartar seu histórico.
                let id = capture.envelope.id
                guard !deletedRecordingIDs.contains(id), try await !deletionJournal.contains(id) else { continue }
                var envelope = capture.envelope
                if envelope.state == "restored" { envelope = try await localRecordingStore.restoredUploadEnvelope(id) }
                guard syncEnabled, !captureIsActive(), !deletedRecordingIDs.contains(id), try await !deletionJournal.contains(id) else { continue }
                // Compatibilidade com capturas locais anteriores ao envio.
                envelope.originDevice = "mac"
                captureUploadMessages[id] = "Enviando áudio ao iCloud…"
                do {
                    // A consulta remota é obrigatória mesmo com recibo local:
                    // ambiente/conta podem mudar e o catálogo pode desaparecer.
                    if try await !importer.isCapturePublished(envelope) {
                        guard !deletedRecordingIDs.contains(id), try await !deletionJournal.contains(id) else { continue }
                        pendingCaptureIDs.insert(id)
                        try await importer.uploadCapture(envelope, directory: capture.directory)
                        guard try await importer.isCapturePublished(envelope) else { throw RecordingDeletionError.conflict }
                    }
                    guard try await importer.publicationScope() == scope else { throw CKError(.notAuthenticated) }
                    guard !deletedRecordingIDs.contains(id), try await !deletionJournal.contains(id) else { continue }
                    if try await localRecordingStore.needsUpload(envelope, scope: scope) {
                        try await localRecordingStore.acknowledge(envelope, scope: scope)
                    }
                    confirmedCaptureIDs.insert(id)
                    pendingCaptureIDs.remove(id)
                    captureUploadMessages[id] = "Sincronizado com o iCloud"
                } catch RecordingDeletionError.deleted {
                    // A leitura direta do pai também é uma prova de exclusão.
                    // Não depende de o tombstone já aparecer no catálogo e
                    // nunca deixa a captura em retentativa de upload infinita.
                    try await deletionJournal.record(.init(recordingID: id, deletedAt: .now,
                        artifactNames: (envelope.restoredTransferManifest?.artifacts ?? envelope.audio.artifacts).map(\.remoteName),
                        localAudioPath: nil))
                    deletedRecordingIDs.insert(id)
                    pendingDeletionCount = try await deletionJournal.entries().filter { !$0.cloudAcknowledged }.count
                    do { try await applyLocalDeletions() }
                    catch { localStorageWarning = "As reuniões excluídas foram ocultadas. A limpeza dos arquivos locais será tentada novamente." }
                } catch {
                    // A pessoa pode excluir enquanto a rede aguardava. Uma
                    // falha atrasada não recria o estado de envio pendente.
                    guard !deletedRecordingIDs.contains(id) else { continue }
                    confirmedCaptureIDs.remove(id)
                    pendingCaptureIDs.insert(id)
                    captureUploadMessages[id] = "Salvo no Mac · envio pendente; nova tentativa automática"
                }
            }
        } catch {
            capturePublicationScope = nil
            confirmedCaptureIDs.removeAll()
            for id in localRecordingIDs {
                pendingCaptureIDs.insert(id)
                captureUploadMessages[id] = "Salvo no Mac · aguardando confirmação do iCloud"
            }
            syncWarning = "Não foi possível confirmar o envio ao iCloud. Os áudios continuam salvos neste Mac."
        }
    }

    func refresh(userInitiated: Bool = false) async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        await restoreCacheIfNeeded()
        do {
            try await applyLocalDeletions()
            guard syncEnabled else { await reloadLocalRecordings(); return }
            try await publishPendingDeletions()
            await publishLocalRecordings()
            let remote = try await importer.librarySnapshot()
            for id in remote.deletedIDs {
                try await deletionJournal.record(RecordingDeletionEntry(recordingID: id, deletedAt: .now,
                    artifactNames: [], localAudioPath: nil))
            }
            deletedRecordingIDs.formUnion(remote.deletedIDs)
            // O marcador durável precede o descarte de cache/arquivos. Uma
            // biblioteca vazia ou falha de rede jamais autoriza essa limpeza.
            var deletionWarning: String?
            do { try await applyLocalDeletions() }
            catch { deletionWarning = "As reuniões excluídas foram ocultadas. A limpeza dos arquivos locais será tentada novamente." }
            let envelopes = remote.envelopes.filter { !deletedRecordingIDs.contains($0.id) }
            let previousStates = Dictionary(uniqueKeysWithValues: recordings.map { ($0.id, $0.state) })
            var refreshed: [MacCloudRecording] = []
            for envelope in envelopes {
                let local = try await importer.existingAudioDirectory(for: envelope)
                let previous = previousStates[envelope.id]
                let state: MacCloudRecordingState
                if previous == .importing {
                    state = .importing
                } else if let local {
                    state = .imported(local)
                } else if case .failed = previous {
                    state = previous ?? .available
                } else {
                    state = .available
                }
                refreshed.append(MacCloudRecording(envelope: envelope, state: state))
            }
            // Um download pode terminar enquanto a leitura do iCloud aguarda.
            // Concilia por identidade, nunca por índice da biblioteca antiga.
            for index in refreshed.indices {
                if let current = recordings.first(where: { $0.id == refreshed[index].id }),
                   current.envelope.audio == refreshed[index].envelope.audio,
                   current.state != previousStates[current.id],
                   case let .imported(directory) = current.state {
                    refreshed[index].state = .imported(directory)
                }
            }
            errorMessage = nil
            lastRefresh = .now
            syncWarning = nil
            do {
                try await cache.replace(envelopes: envelopes, refreshedAt: lastRefresh ?? .now)
                localStorageWarning = deletionWarning
            } catch {
                localStorageWarning = "Não foi possível atualizar a cópia local da biblioteca. Verifique o espaço disponível no Mac."
            }
            recordings = refreshed.filter { !deletedRecordingIDs.contains($0.id) }
            // Cache remoto é substituível; originais criados no Mac não são.
            // Carrega depois de todos os awaits remotos para incluir um stop
            // que tenha terminado enquanto a rede estava respondendo.
            await reloadLocalRecordings()
            for id in recordings.map(\.id) { await syncMeetingMetadata(id) }
            let stale = refinements.values.filter { refinement in
                !recordings.contains(where: {
                    $0.id == refinement.recordingID && $0.envelope.transcript?.id == refinement.sourceTranscriptID
                })
            }
            for refinement in stale {
                refinements.removeValue(forKey: refinement.recordingID)
                pendingRefinementIDs.remove(refinement.id)
            }
            // A publicação é retomada com os mesmos IDs; não executa o modelo.
            let pending = refinements.values.filter { pendingRefinementIDs.contains($0.id) }
            for refinement in pending { await publish(refinement: refinement) }
            await resumeTranscriptionDeliveries()
        } catch {
            syncWarning = "O iCloud está indisponível. O conteúdo já salvo neste Mac continua acessível."
            if userInitiated { errorMessage = syncWarning }
        }
    }

    private func restoreCacheIfNeeded() async {
        guard !didRestoreCache else { return }
        didRestoreCache = true
        do {
            let entries = try await deletionJournal.entries()
            deletedRecordingIDs.formUnion(entries.map(\.recordingID))
            pendingDeletionCount = entries.filter { !$0.cloudAcknowledged }.count
            let saved = try await cache.load()
            for (key, state) in saved.metadataStates ?? [:] where !state.isValid {
                if let id = UUID(uuidString: key) {
                    invalidMetadataStateIDs.insert(id)
                    metadataErrors[id] = MeetingMetadataError.invalid.localizedDescription
                }
            }
            metadataStates = Dictionary((saved.metadataStates ?? [:]).compactMap { key, state in
                guard let id = UUID(uuidString: key), state.isValid, !deletedRecordingIDs.contains(id) else { return nil }
                return (id, state)
            }, uniquingKeysWith: { _, last in last })
            readingSelections = Dictionary((saved.readingSelections ?? [:]).compactMap { key, value in
                guard let id = UUID(uuidString: key), !deletedRecordingIDs.contains(id) else { return nil }
                return (id, value)
            }, uniquingKeysWith: { _, last in last })
            localMetadata = Dictionary((saved.localMetadata ?? [:]).compactMap { key, value in
                guard let id = UUID(uuidString: key), value.isValid, !deletedRecordingIDs.contains(id) else { return nil }
                return (id, value)
            }, uniquingKeysWith: { _, last in last })
            var restored: [MacCloudRecording] = []
            for envelope in saved.envelopes where !deletedRecordingIDs.contains(envelope.recordingID) {
                let local = try? await importer.existingAudioDirectory(for: envelope)
                restored.append(MacCloudRecording(envelope: envelope, state: local.map { .imported($0) } ?? .available))
            }
            recordings = restored
            lastRefresh = saved.lastSuccessfulRefresh
            for entry in saved.refinements {
                guard !deletedRecordingIDs.contains(entry.refinement.recordingID) else { continue }
                refinements[entry.refinement.recordingID] = entry.refinement
                if entry.needsUpload { pendingRefinementIDs.insert(entry.refinement.id) }
            }
        } catch {
            localStorageWarning = "A cópia local da biblioteca não pôde ser lida. O arquivo foi preservado; as reuniões ainda podem ser consultadas pelo iCloud."
        }
    }

    func isRefinementPendingUpload(for recordingID: UUID) -> Bool {
        refinement(for: recordingID).map { pendingRefinementIDs.contains($0.id) } ?? false
    }

    func dismissError() {
        errorMessage = nil
    }

    /// Fila durável também no Mac. A intenção é gravada antes de ocultar a
    /// reunião; o UUID confirmado não depende da seleção atual da sidebar.
    func deleteRecording(id: UUID) async {
        guard !deletingRecordingIDs.contains(id),
              let envelope = recordings.first(where: { $0.id == id })?.envelope else { return }
        deletingRecordingIDs.insert(id)
        defer { deletingRecordingIDs.remove(id) }
        do {
            let auxiliary = envelope.state == "restored" ? try await localRecordingStore.restoredUploadArtifactNames(id) : []
            try await deletionJournal.record(RecordingDeletionEntry(recordingID: id, deletedAt: .now,
                artifactNames: Array(Set(envelope.audio.artifacts.map(\.remoteName) + auxiliary)), localAudioPath: nil))
        } catch {
            errorMessage = "A exclusão não foi registrada. Os dados foram preservados. \(error.localizedDescription)"
            return
        }
        deletedRecordingIDs.insert(id)
        pendingDeletionCount = (try? await deletionJournal.entries().filter { !$0.cloudAcknowledged }.count) ?? 1
        do { try await applyLocalDeletions() }
        catch { localStorageWarning = "Exclusão registrada. A limpeza dos arquivos locais será tentada novamente." }
        do {
            try await publishPendingDeletions()
            syncWarning = nil
        } catch {
            syncWarning = "Exclusão salva neste Mac. Será sincronizada quando o iCloud estiver disponível."
        }
    }

    private func applyLocalDeletions() async throws {
        guard !deletedRecordingIDs.isEmpty else { return }
        recordings.removeAll { deletedRecordingIDs.contains($0.id) }
        localRecordingIDs.subtract(deletedRecordingIDs)
        confirmedCaptureIDs.subtract(deletedRecordingIDs)
        for id in deletedRecordingIDs {
            metadataStates.removeValue(forKey: id)
            metadataErrors.removeValue(forKey: id)
            readingSelections.removeValue(forKey: id)
            localMetadata.removeValue(forKey: id)
            pendingCaptureIDs.remove(id)
            captureUploadMessages.removeValue(forKey: id)
            if let old = refinements.removeValue(forKey: id) { pendingRefinementIDs.remove(old.id) }
            transcriptionDeliveryVersions.removeValue(forKey: id)
            transcriptionDeliveryRevisions.removeValue(forKey: id)
            transcriptionDeliveryMessages.removeValue(forKey: id)
        }
        try await cache.remove(recordingIDs: deletedRecordingIDs)
        try await deletionPurger.removeCopies(for: deletedRecordingIDs)
    }

    private func publishPendingDeletions() async throws {
        guard syncEnabled, !isPublishingDeletions else { return }
        isPublishingDeletions = true
        defer { isPublishingDeletions = false }
        let entries = try await deletionJournal.entries()
        pendingDeletionCount = entries.filter { !$0.cloudAcknowledged }.count
        for entry in entries {
            // Um upload pode terminar depois de o tombstone e sua limpeza
            // terem sido confirmados. Recolhe derivados tardios ao reabrir e
            // no máximo a cada cinco minutos, como já acontece no iPhone.
            if entry.cloudAcknowledged, let last = lastDeletionSweep[entry.recordingID] {
                let elapsed = deletionSweepDate().timeIntervalSince(last)
                if elapsed >= 0, elapsed < 300 { continue }
            }
            try await importer.delete(entry)
            if !entry.cloudAcknowledged { try await deletionJournal.acknowledge(entry.recordingID) }
            lastDeletionSweep[entry.recordingID] = deletionSweepDate()
        }
        pendingDeletionCount = (try await deletionJournal.entries()).filter { !$0.cloudAcknowledged }.count
    }

    /// Confirma persistência na fila local, não recebimento pelo iPhone.
    @discardableResult
    func sendTranscription(_ checkpoint: MacTranscriptionCheckpoint, version suppliedVersion: CloudMacTranscription? = nil) async -> Bool {
        let id = checkpoint.recordingID
        guard recordings.first(where: { $0.id == id })?.envelope.state != "restored" else {
            transcriptionDeliveryMessages[id] = "Esta reunião foi restaurada localmente. O envio integral de backups ao iPhone ainda não está disponível."
            return false
        }
        if localRecordingIDs.contains(id) { await publishLocalRecordings() }
        guard let envelope = recordings.first(where: { $0.id == id })?.envelope,
              checkpoint.isComplete, checkpoint.matches(envelope) else { return false }
        // O envio simples continua em v2, compatível com o iPhone anterior.
        let version = suppliedVersion ?? CloudMacTranscription(schemaVersion: 2, recordingID: id,
            sourceTranscriptID: checkpoint.sourceTranscriptID, sourceAudio: checkpoint.sourceAudio,
            createdAt: .now, transcript: checkpoint.transcript, analysis: checkpoint.analysis)
        guard version.hasOriginalContent(checkpoint.transcript),
              version.isValid(for: id, audio: envelope.audio, transcriptID: envelope.transcript?.id) else {
            transcriptionDeliveryMessages[id] = "A origem mudou ou esta versão não é válida. O resultado local foi preservado."
            return false
        }
        do {
            let needsUpload = try await transcriptionDelivery.enqueue(version)
            transcriptionDeliveryRevisions[id] = version.revisionID
            transcriptionDeliveryVersions[id] = version
            if needsUpload {
                await publish(transcription: version)
            } else {
                transcriptionDeliveryMessages[id] = "Esta versão já foi enviada ao iCloud."
            }
            return true
        } catch {
            transcriptionDeliveryMessages[id] = "Não foi possível salvar a fila de envio no Mac. Tente novamente."
            return false
        }
    }

    private func resumeTranscriptionDeliveries() async {
        do {
            for entry in try await transcriptionDelivery.entries() {
                guard !deletedRecordingIDs.contains(entry.version.recordingID) else { continue }
                transcriptionDeliveryVersions[entry.version.recordingID] = entry.version
                if entry.needsUpload { await publish(transcription: entry.version) }
                else {
                    transcriptionDeliveryRevisions[entry.version.recordingID] = entry.version.revisionID
                    transcriptionDeliveryMessages[entry.version.recordingID] = "Versão enviada ao iCloud. O iPhone a recebe na próxima sincronização."
                }
            }
            if await transcriptionDelivery.hasUnreadableEntries {
                localStorageWarning = "Um envio local não pôde ser lido e foi preservado. As outras transcrições continuam sincronizando."
            }
        } catch { localStorageWarning = "Não foi possível ler a fila de transcrições. Os arquivos locais foram preservados." }
    }

    private func publish(transcription: CloudMacTranscription) async {
        let id = transcription.recordingID
        guard recordings.first(where: { $0.id == id })?.envelope.state != "restored" else {
            transcriptionDeliveryMessages[id] = "Reunião restaurada localmente · nenhum envio ao iCloud iniciado"
            return
        }
        guard syncEnabled else {
            transcriptionDeliveryMessages[id] = "Versão salva no Mac · envio aguardando reativar sincronização"
            return
        }
        guard let envelope = recordings.first(where: { $0.id == id })?.envelope,
              transcription.isValid(for: id, audio: envelope.audio, transcriptID: envelope.transcript?.id) else {
            transcriptionDeliveryMessages[id] = "A reunião mudou no iPhone. A versão anterior do Mac não será enviada."
            return
        }
        guard publishingTranscriptions.insert(id).inserted else { return }
        defer { publishingTranscriptions.remove(id) }
        transcriptionDeliveryRevisions[id] = transcription.revisionID
        transcriptionDeliveryMessages[id] = "Enviando versão ao iCloud…"
        do {
            try await importer.save(transcription: transcription)
            try await transcriptionDelivery.acknowledge(transcription)
            if transcriptionDeliveryRevisions[id] == transcription.revisionID {
                transcriptionDeliveryMessages[id] = "Versão enviada ao iCloud. O iPhone a recebe na próxima sincronização."
            }
        } catch {
            if transcriptionDeliveryRevisions[id] == transcription.revisionID {
                transcriptionDeliveryMessages[id] = "Versão salva no Mac. O envio será retomado automaticamente, sem transcrever novamente."
            }
        }
    }

    func deliveryMessage(for checkpoint: MacTranscriptionCheckpoint) -> String? {
        let id = checkpoint.recordingID
        if recordings.first(where: { $0.id == id })?.envelope.state == "restored" {
            return "O áudio e o histórico restaurados são enviados automaticamente pela sincronização do iCloud. Novas versões posteriores exigem uma futura atualização do histórico."
        }
        guard let message = transcriptionDeliveryMessages[id] else {
            return checkpoint.analysis == nil ? nil : "Resumo salvo no Mac. Envie esta versão para disponibilizá-lo no iPhone."
        }
        if let sent = transcriptionDeliveryVersions[id], sent.speakers != nil {
            guard sent.hasOriginalContent(checkpoint.transcript), sent.analysis?.id == checkpoint.analysis?.id else {
                return "Há texto ou resumo novo no Mac. Envie uma nova versão para atualizar o iPhone."
            }
            return message + " O último envio inclui vozes do Mac; correções posteriores exigem novo envio."
        }
        guard transcriptionDeliveryRevisions[id] == (checkpoint.analysis?.id ?? checkpoint.transcriptID) else {
            return "Há um resumo novo salvo no Mac. Envie esta versão para atualizar o iPhone."
        }
        return message
    }

    func importAudio(for id: UUID, reportErrors: Bool = true) async {
        guard let index = recordings.firstIndex(where: { $0.id == id }),
              recordings[index].state != .importing else { return }
        let envelope = recordings[index].envelope
        recordings[index].state = .importing
        do {
            let directory = try await importer.importOriginalAudio(for: envelope)
            if deletedRecordingIDs.contains(id) {
                try await deletionPurger.removeCopies(for: [id])
                return
            }
            if let currentIndex = recordings.firstIndex(where: { $0.id == id }) {
                recordings[currentIndex].state = recordings[currentIndex].envelope.audio == envelope.audio
                    ? .imported(directory) : .available
            }
            errorMessage = nil
        } catch {
            if deletedRecordingIDs.contains(id) {
                do { try await deletionPurger.removeCopies(for: [id]) }
                catch { localStorageWarning = "A limpeza do áudio excluído será tentada novamente." }
                return
            }
            if let currentIndex = recordings.firstIndex(where: { $0.id == id }) {
                recordings[currentIndex].state = .failed(error.localizedDescription)
            }
            if reportErrors { errorMessage = error.localizedDescription }
        }
    }

    func refinement(for recordingID: UUID) -> CloudMacRefinement? {
        guard let refinement = refinements[recordingID],
              let current = recordings.first(where: { $0.id == recordingID }),
              let transcript = current.envelope.transcript,
              refinement.isValid(for: recordingID, transcript: transcript, duration: current.envelope.duration) else { return nil }
        return refinement
    }

    func refinementError(for recordingID: UUID) -> String? {
        refinementErrorByRecording[recordingID]
    }

    func isSavingSpeakerEdits(for recordingID: UUID) -> Bool {
        savingSpeakerEditsRecordingID == recordingID
    }

    func speakerEditError(for recordingID: UUID) -> String? {
        speakerEditErrorByRecording[recordingID]
    }

    /// Busca o refinamento somente quando uma reunião é aberta. Assim, a
    /// atualização periódica da biblioteca continua barata mesmo com muitas
    /// gravações sincronizadas.
    func loadRefinement(for recordingID: UUID) async {
        guard syncEnabled else { return }
        guard let envelope = recordings.first(where: { $0.id == recordingID })?.envelope else { return }
        // Um resultado local ainda não enviado não é substituído pela versão
        // anterior que estiver no servidor.
        guard !isRefinementPendingUpload(for: recordingID) else { return }
        do {
            guard let refinement = try await importer.refinement(for: recordingID),
                  let transcript = envelope.transcript,
                  refinement.isValid(for: recordingID, transcript: transcript, duration: envelope.duration),
                  recordings.first(where: { $0.id == recordingID })?.envelope.transcript?.id == refinement.sourceTranscriptID,
                  !isRefinementPendingUpload(for: recordingID) else { return }
            if let current = self.refinement(for: recordingID), current.createdAt > refinement.createdAt { return }
            refinements[recordingID] = refinement
            do {
                try await cache.save(refinement: refinement, needsUpload: false)
            } catch {
                localStorageWarning = "O resultado está disponível nesta sessão, mas não pôde ser salvo no Mac. Verifique o espaço disponível."
            }
        } catch {
            // Uma indisponibilidade de rede preserva o último resultado local.
        }
    }

    func refine(recordingID: UUID, profile: MacRefinementProfile) async {
        guard refiningRecordingID == nil,
              let envelope = recordings.first(where: { $0.id == recordingID })?.envelope,
              let transcript = envelope.transcript else { return }
        refiningRecordingID = recordingID
        refinementErrorByRecording[recordingID] = nil
        defer { refiningRecordingID = nil }

        do {
            let analysis = try await refinementEngine.refine(transcript: transcript, profile: profile, context: envelope.analysisContext)
            let refinement = CloudMacRefinement(
                schemaVersion: CloudMacRefinement.currentSchemaVersion,
                id: UUID(),
                recordingID: recordingID,
                sourceTranscriptID: transcript.id,
                createdAt: .now,
                profileRaw: profile.rawValue,
                analysis: analysis,
                engineVersion: "Apple Foundation Models • Mac"
            )
            guard recordings.first(where: { $0.id == recordingID })?.envelope.transcript?.id == transcript.id else {
                throw MacLibraryCacheError.transcriptChanged
            }
            guard refinement.isValid(for: recordingID, transcript: transcript, duration: envelope.duration) else {
                throw MacLibraryCacheError.invalidRefinement
            }
            try await cache.save(refinement: refinement, needsUpload: true)
            if let previous = refinements[recordingID] { pendingRefinementIDs.remove(previous.id) }
            refinements[recordingID] = refinement
            pendingRefinementIDs.insert(refinement.id)
            errorMessage = nil
            await publish(refinement: refinement)
        } catch {
            refinementErrorByRecording[recordingID] = error.localizedDescription
        }
    }

    private func publish(refinement: CloudMacRefinement) async {
        guard syncEnabled else { return }
        let id = refinement.recordingID
        guard refinements[id]?.id == refinement.id,
              let envelope = recordings.first(where: { $0.id == id })?.envelope,
              let transcript = envelope.transcript,
              refinement.isValid(for: id, transcript: transcript, duration: envelope.duration),
              uploadingRecordingIDs.insert(id).inserted else { return }
        defer { uploadingRecordingIDs.remove(id) }
        do {
            try await importer.save(refinement: refinement)
            try await cache.markUploaded(recordingID: id, refinementID: refinement.id)
            pendingRefinementIDs.remove(refinement.id)
            refinementErrorByRecording[id] = nil
        } catch {
            refinementErrorByRecording[id] = "Resultado salvo neste Mac. O envio ao iPhone será retomado automaticamente."
        }
    }

    func saveSpeakerNames(recordingID: UUID, names: [UUID: String]) async -> Bool {
        guard savingSpeakerEditsRecordingID == nil,
              let envelope = recordings.first(where: { $0.id == recordingID })?.envelope,
              let transcript = envelope.transcript,
              let speakers = envelope.speakers else { return false }

        let edits = speakers.compactMap { speaker -> CloudSpeakerNameEdit? in
            let proposed = String((names[speaker.id] ?? speaker.displayName)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .prefix(80))
            guard proposed != speaker.displayName else { return nil }
            return CloudSpeakerNameEdit(speakerID: speaker.id, displayName: proposed)
        }
        guard !edits.isEmpty else { return false }

        savingSpeakerEditsRecordingID = recordingID
        speakerEditErrorByRecording[recordingID] = nil
        defer { savingSpeakerEditsRecordingID = nil }

        do {
            let speakerEdits = CloudMacSpeakerEdits(
                schemaVersion: CloudMacSpeakerEdits.currentSchemaVersion,
                id: UUID(),
                recordingID: recordingID,
                sourceTranscriptID: transcript.id,
                createdAt: .now,
                edits: edits
            )
            try await importer.save(speakerEdits: speakerEdits)
            errorMessage = nil
            return true
        } catch {
            speakerEditErrorByRecording[recordingID] = error.localizedDescription
            return false
        }
    }
}
