import AVFoundation
import Foundation

@MainActor final class SyntheticCaptureDevice: MacCaptureDevice {
    var currentTime: TimeInterval = 0.25
    var isRecording = false
    var onUnexpectedStop: (() -> Void)?
    var starts = 0
    var pauses = 0
    var stops = 0
    var acceptsResume = true
    let url: URL
    init(url: URL) { self.url = url }
    func record() -> Bool {
        guard starts == 0 || acceptsResume else { return false }
        starts += 1; isRecording = true
        if starts == 1 { try! Self.writeTone(to: url) }
        return true
    }
    func pause() { pauses += 1; isRecording = false }
    func stop() { stops += 1; isRecording = false }
    func power() -> Float { -12 }
    static func writeTone(to url: URL) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 11_025)!
        buffer.frameLength = 11_025
        for index in 0..<11_025 { buffer.floatChannelData![0][index] = Float(sin(Double(index) * 2 * .pi * 440 / 44_100) * 0.2) }
        let file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 96_000])
        try file.write(from: buffer)
    }
}

actor EmptyCaptureCloud: MacCloudTransport {
    var online = true
    private var sent: [UUID] = []
    private var published = Set<UUID>()
    private var deleted = Set<UUID>()
    private var holdPublicationID: UUID?
    private var heldPublication: CheckedContinuation<Bool, Error>?
    private var publicationWaiter: CheckedContinuation<Void, Never>?
    private var destination = MacCloudPublicationScope(container: "fixture", environment: "Development", accountHash: "account-a")
    func publicationScope() async throws -> MacCloudPublicationScope {
        guard online else { throw URLError(.notConnectedToInternet) }; return destination
    }
    func isCapturePublished(_ envelope: CloudRecordingEnvelope) async throws -> Bool {
        guard online else { throw URLError(.notConnectedToInternet) }
        if holdPublicationID == envelope.id {
            holdPublicationID = nil
            return try await withCheckedThrowingContinuation {
                heldPublication = $0; publicationWaiter?.resume(); publicationWaiter = nil
            }
        }
        guard !deleted.contains(envelope.id) else { throw RecordingDeletionError.deleted }
        return published.contains(envelope.id)
    }
    func changeDestination(environment: String, account: String) {
        destination = .init(container: "fixture", environment: environment, accountHash: account)
        published.removeAll()
    }
    func losePublication(_ id: UUID) { published.remove(id) }
    func markDeleted(_ id: UUID) { deleted.insert(id); published.remove(id) }
    func holdPublicationCheck(_ id: UUID) { holdPublicationID = id }
    func waitForHeldPublication() async {
        if heldPublication != nil { return }
        await withCheckedContinuation { publicationWaiter = $0 }
    }
    func failHeldPublication() {
        heldPublication?.resume(throwing: URLError(.notConnectedToInternet)); heldPublication = nil
    }
    func uploadedCaptures() -> [UUID] { sent }
    func uploadCapture(_ envelope: CloudRecordingEnvelope, directory: URL) throws {
        guard online else { throw URLError(.notConnectedToInternet) }
        guard !deleted.contains(envelope.id) else { throw RecordingDeletionError.deleted }
        guard envelope.originDevice == "mac", try MacAudioArtifactStore(directory: directory).matches(envelope.audio.artifacts[0]) else {
            throw MacAudioImportError.integrityMismatch
        }
        sent.append(envelope.id)
        published.insert(envelope.id)
    }
    func delete(_ entry: RecordingDeletionEntry) { markDeleted(entry.recordingID) }
    func list() throws -> [CloudRecordingEnvelope] {
        if !online { throw URLError(.notConnectedToInternet) }; return []
    }
    func setOnline(_ value: Bool) { online = value }
    func importOriginalAudio(for envelope: CloudRecordingEnvelope) throws -> URL { throw URLError(.notConnectedToInternet) }
    func existingAudioDirectory(for envelope: CloudRecordingEnvelope) -> URL? { nil }
    func save(refinement: CloudMacRefinement) {}
    func refinement(for recordingID: UUID) -> CloudMacRefinement? { nil }
    func save(speakerEdits: CloudMacSpeakerEdits) {}
    func save(transcription: CloudMacTranscription) {}
}

@main struct MacCaptureChecks {
    @MainActor static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("mac-capture-checks-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MacLocalRecordingStore(root: root.appendingPathComponent("Captures"))
        var devices: [SyntheticCaptureDevice] = []
        var permissionCalls = 0
        let controller = MacRecordingController(store: store, captureMode: .microphone, permission: { permissionCalls += 1; return true }, factory: {
            let device = SyntheticCaptureDevice(url: $0); devices.append(device); return device
        }, preferredLanguage: { "en-US" })
        var saved: [MacLocalRecording] = []
        controller.onSaved = { saved.append($0) }
        controller.title = "Reunião sintética no Mac"
        MacRecordingIntentActions.recording = controller
        MacRecordingIntentActions.libraryReady = { false }
        do { try await MacRecordingIntentActions.perform(.start); preconditionFailure() }
        catch MacRecordingCommandError.unavailable {}
        MacRecordingIntentActions.libraryReady = { true }
        do { try await MacRecordingIntentActions.perform(.resume); preconditionFailure() }
        catch MacRecordingCommandError.noPausedRecording {}
        precondition(devices.isEmpty && saved.isEmpty)
        try await MacRecordingIntentActions.perform(.start)
        do { try await MacRecordingIntentActions.perform(.start); preconditionFailure() }
        catch MacRecordingCommandError.alreadyActive {}
        await controller.start()
        precondition(devices.count == 1 && permissionCalls == 1 && controller.state == .recording)
        try await MacRecordingIntentActions.perform(.pause)
        controller.pause()
        precondition(controller.state == .paused && devices[0].pauses == 1)
        devices[0].acceptsResume = false
        do { try await MacRecordingIntentActions.perform(.resume); preconditionFailure() }
        catch MacRecordingCommandError.failed {}
        precondition(controller.state == .paused && devices.count == 1 && controller.errorMessage != nil)
        devices[0].acceptsResume = true
        try await MacRecordingIntentActions.perform(.resume)
        precondition(controller.state == .recording && devices[0].starts == 2 && devices.count == 1)
        try await MacRecordingIntentActions.perform(.stop)
        let stopped = controller.state == .idle
        precondition(stopped && controller.state == .idle && saved.count == 1 && devices[0].stops == 1)
        _ = await controller.stop()
        precondition(saved.count == 1)
        let original = saved[0]
        let data = try Data(contentsOf: original.directory.appendingPathComponent("audio.m4a"))
        precondition(original.envelope.title == "Reunião sintética no Mac" && original.envelope.duration > 0)
        precondition(original.envelope.languageIdentifier == "en-US")
        precondition(original.envelope.audio.artifacts[0].checksum?.count == 64)
        let restartedStore = MacLocalRecordingStore(root: root.appendingPathComponent("Captures"))
        let reopened = try await restartedStore.recordings(recoverInterrupted: true)
        precondition(reopened.count == 1 && reopened[0].envelope.id == original.envelope.id
            && reopened[0].envelope.audio == original.envelope.audio && reopened[0].envelope.title == original.envelope.title)
        let denied = MacRecordingController(store: store, permission: { false }, factory: { _ in
            preconditionFailure("Acessou microfone sem permissão")
        })
        await denied.start()
        precondition(denied.state == .idle && denied.errorMessage != nil)
        let stillOne = try await store.recordings()
        precondition(stillOne.count == 1)

        var pendingPermission: CheckedContinuation<Bool, Never>?
        let waitingPermission = MacRecordingController(store: store, permission: {
            await withCheckedContinuation { pendingPermission = $0 }
        }, factory: { _ in preconditionFailure("Permissão pendente não autoriza captura") })
        let startPermissionTask = Task { await waitingPermission.start() }
        while pendingPermission == nil { await Task.yield() }
        await waitingPermission.start()
        precondition(waitingPermission.state == .requestingPermission)
        pendingPermission?.resume(returning: false)
        await startPermissionTask.value
        precondition(waitingPermission.state == .idle)

        // Recuperação de arquivo válido cujo índice não chegou a ser salvo.
        let interrupted = MacCaptureDraft(id: UUID(), createdAt: .now, title: "Interrompida")
        let interruptedURL = try await store.begin(interrupted)
        try SyntheticCaptureDevice.writeTone(to: interruptedURL)
        let incomplete = MacCaptureDraft(id: UUID(), createdAt: .now, title: "Container incompleto")
        let incompleteURL = try await store.begin(incomplete)
        try Data([0, 1, 2]).write(to: incompleteURL)
        let recovered = try await restartedStore.recordings(recoverInterrupted: true)
        precondition(Set(recovered.map { $0.envelope.id }) == [original.envelope.id, interrupted.id])
        let recoveryWarning = await restartedStore.recoveryWarning
        precondition(recoveryWarning != nil)
        let incompleteData = try Data(contentsOf: incompleteURL)
        precondition(incompleteData == Data([0, 1, 2]))
        do { _ = try await store.begin(interrupted); preconditionFailure("Sobrescreveu uma sessão existente") }
        catch {}
        let preservedData = try Data(contentsOf: original.directory.appendingPathComponent("audio.m4a"))
        precondition(preservedData == data)

        // Refresh vazio/offline/reabertura não elimina originais do Mac.
        let cloud = EmptyCaptureCloud()
        await cloud.setOnline(false)
        let model = CloudLibraryViewModel(importer: cloud,
            cache: MacLibraryCache(root: root.appendingPathComponent("Library")),
            transcriptionDelivery: MacTranscriptionDelivery(root: root.appendingPathComponent("Delivery")),
            deletionJournal: RecordingDeletionJournal(root: root.appendingPathComponent("Deletions")),
            deletionPurger: MacRecordingDeletionPurger(root: root), localRecordingStore: restartedStore)
        // Recibo legado pertence ao envio pré-TestFlight: não prova presença.
        try JSONEncoder.prometheusCloudEncoder.encode(original.envelope.audio)
            .write(to: original.directory.appendingPathComponent("cloud-upload.json"))
        await model.enableLocalRecordings()
        precondition(model.pendingCaptureIDs.contains(original.envelope.id))
        precondition(model.localRecordingIDs == [original.envelope.id, interrupted.id])
        await model.refresh()
        precondition(Set(model.recordings.map(\.id)) == model.localRecordingIDs)
        let offlineUploads = await cloud.uploadedCaptures()
        precondition(offlineUploads.isEmpty)
        await cloud.setOnline(true)
        await model.refresh()
        let firstUploads = await cloud.uploadedCaptures()
        precondition(Set(firstUploads) == [original.envelope.id, interrupted.id] && firstUploads.count == 2)
        await model.refresh()
        let repeatedUploads = await cloud.uploadedCaptures()
        precondition(repeatedUploads.count == 2)
        let development = try await cloud.publicationScope()
        let restartNeedsUpload = try await restartedStore.needsUpload(original.envelope, scope: development)
        precondition(!restartNeedsUpload)
        await cloud.losePublication(original.envelope.id)
        await model.refresh()
        let repaired = await cloud.uploadedCaptures()
        precondition(repaired.count == 3 && repaired.last == original.envelope.id)
        await cloud.changeDestination(environment: "Production", account: "account-a")
        let production = try await cloud.publicationScope()
        let environmentPending = try await restartedStore.needsUpload(original.envelope, scope: production)
        precondition(environmentPending)
        await model.refresh()
        let migrated = await cloud.uploadedCaptures()
        precondition(migrated.count == 5)
        await cloud.changeDestination(environment: "Production", account: "account-b")
        await model.refresh()
        let accountUploads = await cloud.uploadedCaptures()
        precondition(accountUploads.count == 7)
        let migratedBytes = try Data(contentsOf: original.directory.appendingPathComponent("audio.m4a"))
        precondition(migratedBytes == data)
        await cloud.setOnline(false)
        await model.refresh()
        precondition(model.recordings.count == 2 && model.pendingCaptureIDs.count == 2)

        // Marcador terminal sem entrada no catálogo: a verificação direta da
        // publicação já prova a exclusão, mesmo com snapshot vazio/antigo.
        await cloud.setOnline(true)
        await cloud.markDeleted(original.envelope.id)
        let survivingBytes = try Data(contentsOf: interruptedURL)
        await model.refresh()
        let remoteDeletionApplied = try await RecordingDeletionJournal(root: root.appendingPathComponent("Deletions")).contains(original.envelope.id)
        precondition(remoteDeletionApplied, "Exclusão remota não pode virar envio pendente infinito")
        precondition(model.recordings.map(\.id) == [interrupted.id])
        precondition(!model.pendingCaptureIDs.contains(original.envelope.id))
        precondition(!FileManager.default.fileExists(atPath: original.directory.path))
        let survivingBytesAfterDeletion = try Data(contentsOf: interruptedURL)
        precondition(survivingBytesAfterDeletion == survivingBytes)
        let uploadsAfterDeletion = await cloud.uploadedCaptures()
        precondition(uploadsAfterDeletion.count == 7, "Não reenviar um áudio com tombstone")

        // Uma consulta falha DEPOIS de a pessoa excluir a captura. O erro
        // antigo não pode recolocar seu UUID ou mensagem na fila de envio.
        await cloud.holdPublicationCheck(interrupted.id)
        let latePublication = Task { await model.publishLocalRecordings() }
        await cloud.waitForHeldPublication()
        await model.deleteRecording(id: interrupted.id)
        await cloud.failHeldPublication()
        await latePublication.value
        precondition(model.recordings.isEmpty && model.pendingCaptureIDs.isEmpty)
        precondition(model.localRecordingIDs.isEmpty)
        precondition(model.captureUploadMessages[interrupted.id] == nil)
        try await CloudPublicationChecks.run()

        // Callback atrasado da sessão anterior não para a próxima captura.
        let oldCallback = devices[0].onUnexpectedStop
        await controller.start()
        oldCallback?()
        await Task.yield()
        precondition(controller.state == .recording && devices.count == 2)
        _ = await controller.stop()

        // Quit usa o mesmo stop e aguarda persistência; falha de leitura deixa
        // a sessão recuperável sem começar um novo arquivo no retry.
        var brokenDevice: SyntheticCaptureDevice?
        let brokenController = MacRecordingController(store: store, captureMode: .microphone, permission: { true }, factory: { url in
            let device = SyntheticCaptureDevice(url: url)
            device.acceptsResume = false
            brokenDevice = device
            return device
        })
        await brokenController.start()
        let brokenURL = brokenDevice!.url
        let validData = try Data(contentsOf: brokenURL)
        try Data([0, 1]).write(to: brokenURL)
        let failedSave = await brokenController.stop()
        precondition(!failedSave && brokenController.state == .awaitingSave)
        await brokenController.start()
        precondition(brokenController.state == .awaitingSave)
        try validData.write(to: brokenURL)
        let retried = await brokenController.stop()
        precondition(retried && brokenController.state == .idle)
        try await MacOnlineCaptureChecks.run(root: root)
        try await MacExternalAudioImportChecks.run(root: root)
        try await MacCaptureRecoveryChecks.run(root: root)
        print("PASS: captura, recuperação, fila Mac → iPhone offline/reabertura, retomada sem duplicar/republicar áudio, refresh vazio, callback obsoleto e retry. Sem microfone ou iCloud reais.")
    }
}
