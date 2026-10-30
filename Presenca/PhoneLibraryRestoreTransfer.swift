#if os(iOS)
import Foundation
import SwiftData

@MainActor enum PhoneLibraryRestoreTransfer {
    /// Usa a mesma transação/recuperação da restauração manual, mas conserva
    /// os IDs já remapeados pelo Mac. Não é chamado pelo polling CloudKit ainda.
    @discardableResult static func adopt(_ verified: VerifiedLibraryRestoreTransfer,
                                         in context: ModelContext, support: URL,
                                         captureIsActive: @escaping @MainActor () -> Bool,
                                         beforeSave: () throws -> Void = {}, origin: CloudRecordingEnvelope? = nil) async throws -> Int {
        try Task.checkCancellation()
        guard !captureIsActive() else { throw LibraryRestoreError.busy }
        let manifest = verified.manifest, revision = try manifest.revisionID
        try manifest.validate()
        if let origin { guard origin.restoredTransferManifest == manifest else { throw LibraryRestoreTransferError.conflict } }
        let id = manifest.recordingID
        guard try !RecordingDeletionJournal.markerExists(id) else { throw RecordingDeletionError.deleted }
        if let existing = try context.fetch(FetchDescriptor<Recording>(predicate: #Predicate { $0.id == id })).first {
            guard existing.hasOriginalAudio, existing.audioAsset?.checksum == manifest.audio.checksum,
                  existing.audioAsset?.fileSize == manifest.audio.totalBytes,
                  existing.processingJobs.contains(where: { $0.id == revision }) else { throw LibraryRestoreTransferError.conflict }
            return 0 // Retry nunca desfaz edições locais feitas após receber.
        }
        guard !context.hasChanges else { throw LibraryRestoreError.pendingEdits }
        try PhoneLibraryRestore.recover(in: context, support: support)
        let original = try PhoneLibraryRestore.plan(stage: verified.stage, in: context, support: support)
        guard original.items.count == 1, original.skippedCount == 0, let item = original.items.first else {
            throw LibraryRestoreTransferError.conflict
        }
        let preserved = LibraryRestorePlan(id: original.id, items: [.init(sourceID: item.sourceID, id: manifest.recordingID,
            title: item.title, checksum: item.checksum, byteCount: item.byteCount, documentHash: item.documentHash)],
            skippedCount: 0, stage: original.stage)
        let worker = Task.detached(priority: .utility) {
            for artifact in manifest.artifacts {
                let name = artifact.remoteName == manifest.document.remoteName ? "meeting.json" : artifact.remoteName
                let file = verified.stage.directory.appendingPathComponent("recordings/\(id.uuidString.lowercased())/\(name)")
                try LibraryRestoreTransferFiles.verify(file, artifact: artifact, beneath: verified.stage.directory)
            }
            return try PhoneLibraryRestore.validateAudio(preserved)
        }
        // Container permanece vivo durante a validação longa fora do MainActor.
        let owner = context.container
        defer { withExtendedLifetime(owner) {} }
        let validated = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
        try Task.checkCancellation()
        return try PhoneLibraryRestore.commit(validated, in: context, support: support,
            captureIsActive: captureIsActive, beforeSave: beforeSave, transferRevision: revision, transferOrigin: origin)
    }
}
#endif
