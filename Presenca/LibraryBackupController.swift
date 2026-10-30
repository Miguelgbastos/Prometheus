import Foundation
import CryptoKit
import Observation

@MainActor @Observable final class LibraryBackupController {
    private(set) var isPreparing = false
    private(set) var isCancelling = false
    private(set) var progress: LibraryBackupProgress?
    private(set) var preparedURL: URL?
    private(set) var errorMessage: String?
    private var task: Task<Void, Never>?
    private var generation = UUID()
    private var preparedRoot: URL?
    func resetPrepared() {
        guard !isPreparing else { return }
        preparedURL = nil; progress = nil; errorMessage = nil
        preparedRoot = nil
    }
    func discardPrepared() {
        guard !isPreparing, let preparedURL, let preparedRoot else { return }
        do {
            try LibraryBackupBuilder.discard(preparedURL, root: preparedRoot)
            resetPrepared()
        } catch {
            errorMessage = "Não foi possível remover a cópia temporária. Nenhuma gravação foi alterada. \(error.localizedDescription)"
        }
    }

    func start(includeAudio: Bool, sourceDevice: String, root: URL? = nil,
               captureIsActive: @escaping @MainActor () -> Bool,
               snapshot: @escaping @MainActor () async throws -> [LibraryBackupInput]) {
        guard !isPreparing else { return }
        guard !captureIsActive() else { errorMessage = LibraryBackupError.captureActive.localizedDescription; return }
        resetPrepared()
        isPreparing = true; isCancelling = false; progress = nil; preparedURL = nil; errorMessage = nil
        generation = UUID()
        let token = generation
        task = Task {
            var built: URL?, exportRoot: URL?
            defer { isPreparing = false; isCancelling = false; task = nil }
            do {
                let folder = try root ?? LibraryBackupBuilder.defaultRoot()
                exportRoot = folder
                let inputs = try await snapshot()
                let identity = try await Task.detached(priority: .utility) { try Self.identity(inputs) }.value
                try Task.checkCancellation()
                guard !captureIsActive() else { throw LibraryBackupError.captureActive }
                let target = self
                let worker = Task.detached(priority: .utility) {
                    LibraryBackupBuilder.cleanup(root: folder)
                    return try LibraryBackupBuilder.build(inputs, includeAudio: includeAudio, sourceDevice: sourceDevice, root: folder) { value in
                        Task { @MainActor in
                            guard target.generation == token, target.isPreparing, !target.isCancelling else { return }
                            // Callbacks podem chegar fora de ordem; não recua.
                            if value.completedFiles >= (target.progress?.completedFiles ?? 0),
                               value.copiedAudioBytes >= (target.progress?.copiedAudioBytes ?? 0) { target.progress = value }
                        }
                    }
                }
                let url = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                built = url
                try Task.checkCancellation()
                guard !captureIsActive() else { throw LibraryBackupError.captureActive }
                let latest = try await snapshot()
                let latestIdentity = try await Task.detached(priority: .utility) { try Self.identity(latest) }.value
                try Task.checkCancellation()
                guard !captureIsActive(), latestIdentity == identity else { throw LibraryBackupError.sourceChanged }
                preparedURL = url
                preparedRoot = folder
            } catch {
                if let built, let exportRoot { try? LibraryBackupBuilder.discard(built, root: exportRoot) }
                errorMessage = error is CancellationError ? "Preparação cancelada. Nenhum original foi alterado." : error.localizedDescription
            }
        }
    }
    func cancel() {
        guard isPreparing else { return }
        isCancelling = true
        task?.cancel()
    }
    nonisolated private static func identity(_ inputs: [LibraryBackupInput]) throws -> Data {
        var hash = SHA256()
        for input in inputs.sorted(by: { $0.document.recordingID.uuidString < $1.document.recordingID.uuidString }) {
            hash.update(data: try LibraryBackupBuilder.encoder().encode(input.document))
            for audio in input.audio {
                hash.update(data: Data((audio.relativeName + "\n" + audio.source.path + "\n" + (audio.checksum ?? "") + "\n" + String(audio.expectedByteCount ?? -1)).utf8))
            }
        }
        return Data(hash.finalize())
    }
}
