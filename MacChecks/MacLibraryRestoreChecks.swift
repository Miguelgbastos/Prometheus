import AppKit
import AVFoundation
import CryptoKit
import Foundation
import SwiftUI

actor RestoreCloudFixture: MacCloudTransport {
    private(set) var uploads = 0
    private var published = Set<UUID>()
    func publicationScope() async -> MacCloudPublicationScope { .init(container: "fixture", environment: "Production", accountHash: "test") }
    func isCapturePublished(_ envelope: CloudRecordingEnvelope) async -> Bool { published.contains(envelope.id) }
    func uploadCapture(_ envelope: CloudRecordingEnvelope, directory: URL) throws {
        let manifest = try required(envelope.restoredTransferManifest)
        for artifact in manifest.artifacts { try LibraryRestoreTransferFiles.verify(directory.appendingPathComponent(artifact.remoteName), artifact: artifact, beneath: directory) }
        uploads += 1
        published.insert(envelope.id)
    }
    private func required<T>(_ value: T?) throws -> T { guard let value else { throw LibraryRestoreTransferError.unsupported }; return value }
    func delete(_ entry: RecordingDeletionEntry) {}
    func list() -> [CloudRecordingEnvelope] { [] }
    func importOriginalAudio(for envelope: CloudRecordingEnvelope) throws -> URL { throw URLError(.notConnectedToInternet) }
    func existingAudioDirectory(for envelope: CloudRecordingEnvelope) -> URL? { nil }
    func save(refinement: CloudMacRefinement) {}
    func refinement(for recordingID: UUID) -> CloudMacRefinement? { nil }
    func save(speakerEdits: CloudMacSpeakerEdits) {}
    func save(transcription: CloudMacTranscription) {}
}

@main struct MacLibraryRestoreChecks {
    @MainActor static func main() async throws {
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        let fm = FileManager.default
        let root = URL(fileURLWithPath: "/private/tmp/mac-restore-check-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let source = root.appendingPathComponent("fixture.m4a")
        try tone(source)
        let duration = try AVAudioPlayer(contentsOf: source).duration
        let bytes = try Data(contentsOf: source)
        let checksum = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let speaker = CloudSpeaker(id: UUID(), displayName: "Pessoa sintética", localLabel: "Voz 1", manuallyAdjusted: true)
        let transcript = CloudTranscript(id: UUID(), languageIdentifier: "pt-BR", engine: "Fixture", engineVersion: "1",
            text: "Vamos preparar a próxima entrega.", segments: [.init(id: UUID(), startTime: 0, endTime: 0.8,
                text: "Vamos preparar a próxima entrega.", speakerID: speaker.id, confidence: 0.9)])
        let analysis = CloudMeetingAnalysis(id: UUID(), summary: "Preparação da entrega.", items: [.init(id: UUID(), kind: "keyPoint",
            text: "Próxima entrega", sourceTimestamp: 0, assignee: nil, dueDate: nil)])
        let result = LibraryBackupDocument.Result(id: UUID(), createdAt: .now, kind: "initial", sourceTranscriptID: transcript.id,
            transcript: transcript.text, summary: analysis.summary, profile: "balanced")
        let doc = LibraryBackupDocument(recordingID: UUID(), title: "Planejamento — dados sintéticos", createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            startedAt: nil, endedAt: nil, duration: duration, timeZoneIdentifier: "America/Sao_Paulo", notes: "Notas originais",
            transcripts: [transcript], speakers: [speaker], analyses: [.init(sourceTranscriptID: transcript.id, createdAt: nil, engineVersion: "Fixture", value: analysis)],
            results: [result], selectedTranscriptID: transcript.id)
        let online = root.appendingPathComponent("online-sources.mov")
        let onlineBytes = Data([9, 2, 6, 4])
        try onlineBytes.write(to: online)
        let zip = try LibraryBackupBuilder.build([.init(document: doc, audio: [.init(relativeName: "audio.m4a", source: source, allowedRoot: root,
            checksum: checksum), .init(relativeName: "originals/online-sources.mov", source: online, allowedRoot: root)])], includeAudio: true, sourceDevice: "Fixture", root: root.appendingPathComponent("exports"))
        let stageRoot = root.appendingPathComponent("LibraryRestoreStaging")
        try log("stage inicial")
        let stage = try LibraryBackupInspector.stage(zip, beneath: stageRoot, maximumMeetings: 20, requireAudio: true)
        defer { try? stage.discard(beneath: stageRoot) }
        let captureRoot = root.appendingPathComponent("Captures")
        let store = MacLocalRecordingStore(root: captureRoot)
        let plan = try await store.restorePlan(stage, known: [])
        precondition(plan.items.count == 1 && plan.skipped == 0 && plan.items[0].id != doc.recordingID)
        try log("commit inicial")
        let count = try await store.restore(plan, known: [])
        precondition(count == 1)
        let journalData = try Data(contentsOf: captureRoot.appendingPathComponent(".restore-journals/\(plan.id.uuidString.lowercased()).json"))
        precondition(!String(decoding: journalData, as: UTF8.self).contains("Planejamento"))
        precondition(!String(decoding: journalData, as: UTF8.self).contains("entrega"))
        let restored = try await store.recordings()
        let restoredID = plan.items[0].id
        precondition(restored.count == 1 && restored[0].envelope.id == restoredID)
        let envelope = restored[0].envelope
        precondition(envelope.state == "restored" && envelope.macWorkRequest == nil && envelope.enrichmentWorkKey() == nil)
        precondition(envelope.transcript?.id != transcript.id && envelope.transcript?.segments[0].speakerID == envelope.speakers?[0].id)
        precondition(envelope.speakers?[0].displayName == speaker.displayName && envelope.analysisForCurrentTranscript?.summary == analysis.summary)
        let restoredBytes = try Data(contentsOf: restored[0].directory.appendingPathComponent("audio.m4a"))
        precondition(restoredBytes == bytes)
        let restoredOnline = try Data(contentsOf: restored[0].directory.appendingPathComponent("originals/online-sources.mov"))
        precondition(restoredOnline == onlineBytes)
        let sourceOffer = try await store.prepareRestoredTransfer(restoredID)
        precondition(sourceOffer.manifest.schemaVersion == 2 && sourceOffer.manifest.originals?.count == 1)
        let sourcesStageRoot = root.appendingPathComponent("source-transfer/LibraryRestoreStaging")
        let verifiedSources = try await LibraryRestoreTransferReceiver.receive(sourceOffer.manifest, beneath: sourcesStageRoot) { artifact, destination in
            if artifact.remoteName == "restored-backup.json" { try sourceOffer.documentData.write(to: destination) }
            else {
                guard let source = sourceOffer.files.first(where: { $0.artifact.remoteName == artifact.remoteName }) else { throw LibraryRestoreTransferError.integrity }
                try FileManager.default.copyItem(at: source.source, to: destination)
            }
        }
        let receivedSource = verifiedSources.stage.directory.appendingPathComponent("recordings/\(restoredID.uuidString.lowercased())/originals/online-sources.mov")
        let receivedBytes = try Data(contentsOf: receivedSource)
        precondition(receivedBytes == onlineBytes)
        try verifiedSources.stage.discard(beneath: sourcesStageRoot)
        let repeated = try await store.restorePlan(stage, known: [])
        precondition(repeated.items.isEmpty && repeated.skipped == 1)
        let archived = try MacRestoreDocument.retainingHistory(.init(recordingID: restoredID, title: "Título atualizado", createdAt: doc.createdAt,
            startedAt: nil, endedAt: nil, duration: duration, timeZoneIdentifier: doc.timeZoneIdentifier, notes: "Notas editadas",
            transcripts: [envelope.transcript!], speakers: envelope.speakers!, analyses: [], results: [], selectedTranscriptID: envelope.transcript?.id),
            directory: restored[0].directory)
        precondition(archived.title == "Título atualizado" && archived.notes == "Notas editadas" && archived.results.count == 1 && archived.analyses.count == 1)
        precondition(archived.results[0].sourceTranscriptID == archived.transcripts[0].id && archived.results[0].id != result.id)
        let reexport = try LibraryBackupBuilder.build([.init(document: archived, audio: [.init(relativeName: "audio.m4a",
            source: restored[0].directory.appendingPathComponent("audio.m4a"), allowedRoot: restored[0].directory, checksum: checksum)])],
            includeAudio: true, sourceDevice: "Fixture", root: root.appendingPathComponent("reexport"))
        try log("stage da reexportação")
        try log("documento válido: \(archived.isValid); reuniões \(archived.recordingID)")
        let indexData = try unzip(reexport, "metadata.json")
        let index = try JSONDecoder.prometheusCloudDecoder.decode(LibraryBackupIndex.self, from: indexData)
        for entry in index.files {
            let data = try unzip(reexport, entry.path)
            let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            try log("entrada \(entry.path): tamanho=\(data.count) hashCorreto=\(digest == entry.sha256)")
            if entry.path.hasSuffix("meeting.json") {
                let value = try JSONDecoder.prometheusCloudDecoder.decode(LibraryBackupDocument.self, from: data)
                try log("documento decodificado: \(value.isValid)")
            }
        }
        let reStage = try LibraryBackupInspector.stage(reexport, beneath: stageRoot, requireAudio: true)
        precondition(reStage.documents[0] == archived)
        try reStage.discard(beneath: stageRoot)
        // O checksum também evita duplicatas sob outro ID de origem.
        let duplicate = try await MacLocalRecordingStore(root: root.appendingPathComponent("HashDedup")).restorePlan(stage, known: [envelope])
        precondition(duplicate.items.isEmpty && duplicate.skipped == 1)
        // Mudança local depois da revisão impede publicação.
        let changedStore = MacLocalRecordingStore(root: root.appendingPathComponent("Changed"))
        let changedPlan = try await changedStore.restorePlan(stage, known: [])
        do { _ = try await changedStore.restore(changedPlan, known: [envelope]); preconditionFailure("Aceitou biblioteca alterada") }
        catch MacLibraryRestoreError.changed {}
        // Falha antes do único ponto de publicação limpa somente cópias próprias.
        let failedRoot = root.appendingPathComponent("Failure")
        let failedStore = MacLocalRecordingStore(root: failedRoot)
        let failedPlan = try await failedStore.restorePlan(stage, known: [])
        do { _ = try await failedStore.restore(failedPlan, known: [], beforePublish: { throw LibraryBackupError.invalid }); preconditionFailure() }
        catch LibraryBackupError.invalid {}
        let failedRecords = try await failedStore.recordings(); precondition(failedRecords.isEmpty)
        // Encerramento anterior ao commit: todas as pastas ficam invisíveis;
        // nova preparação recupera o recibo e permite tentar novamente.
        let marker = captureRoot.appendingPathComponent(".restore-committed/\(plan.id.uuidString.lowercased()).json")
        let markerBytes = try Data(contentsOf: marker)
        try fm.removeItem(at: marker)
        let hidden = try await store.recordings(); precondition(hidden.isEmpty)
        let recovered = try await store.restorePlan(stage, known: [])
        precondition(recovered.items.count == 1 && !fm.fileExists(atPath: restored[0].directory.path))
        _ = try await store.restore(recovered, known: [])
        let finalRecords = try await store.recordings(); precondition(finalRecords.count == 1)
        let offer = try await store.prepareRestoredTransfer(finalRecords[0].envelope.id)
        precondition(offer.manifest.recordingID == finalRecords[0].envelope.id && offer.files.count == 2)
        precondition(offer.files[0].source == finalRecords[0].directory.appendingPathComponent("audio.m4a"))
        let revision = try offer.manifest.revisionID
        let repeatedOffer = try await store.prepareRestoredTransfer(finalRecords[0].envelope.id)
        let repeatedRevision = try repeatedOffer.manifest.revisionID
        precondition(repeatedRevision == revision)
        let received = try await LibraryRestoreTransferReceiver.receive(offer.manifest, beneath: stageRoot) { artifact, target in
            if artifact.remoteName == offer.manifest.document.remoteName { try offer.documentData.write(to: target, options: .withoutOverwriting) }
            else {
                guard let source = offer.files.first(where: { $0.artifact == artifact }) else { throw LibraryRestoreTransferError.integrity }
                try FileManager.default.copyItem(at: source.source, to: target)
            }
        }
        let receivedDocument = received.stage.documents[0]
        precondition(receivedDocument.recordingID == finalRecords[0].envelope.id && receivedDocument.results.count == 1)
        precondition(receivedDocument.speakers[0].displayName == speaker.displayName)
        try received.stage.discard(beneath: stageRoot)
        let originalBytes = try Data(contentsOf: source)
        precondition(!markerBytes.isEmpty && originalBytes == bytes)
        // Não sobrescreve uma pasta que apareceu depois da revisão.
        let collisionStore = MacLocalRecordingStore(root: root.appendingPathComponent("Collision"))
        let collisionPlan = try await collisionStore.restorePlan(stage, known: [])
        let collision = try await collisionStore.directory(for: collisionPlan.items[0].id)
        try fm.createDirectory(at: collision, withIntermediateDirectories: true)
        let sentinel = collision.appendingPathComponent("keep.txt"); try Data([42]).write(to: sentinel)
        do { _ = try await collisionStore.restore(collisionPlan, known: []); preconditionFailure() }
        catch MacLibraryRestoreError.changed {}
        let sentinelBytes = try Data(contentsOf: sentinel)
        precondition(sentinelBytes == Data([42]))
        // Biblioteca real é substituída por transporte falso e caches temporários.
        let cloud = RestoreCloudFixture()
        let library = CloudLibraryViewModel(importer: cloud,
            cache: MacLibraryCache(root: root.appendingPathComponent("Cache")),
            deletionJournal: RecordingDeletionJournal(root: root.appendingPathComponent("Deletion")),
            deletionPurger: MacRecordingDeletionPurger(root: root.appendingPathComponent("Purge")), localRecordingStore: store)
        await library.enableLocalRecordings(); await library.publishLocalRecordings()
        let uploads = await cloud.uploads
        precondition(uploads == 1 && library.recordings.count == 1 && library.pendingCaptureIDs.isEmpty)
        await library.publishLocalRecordings()
        let repeatedUploads = await cloud.uploads
        precondition(repeatedUploads == 1)
        let cachedInventory = try await store.restoredUploadArtifactNames(library.recordings[0].id)
        precondition(cachedInventory.contains("restored-backup.json"))
        let localEnvelope = library.recordings[0].envelope
        let localCheckpoint = MacTranscriptionCheckpoint(schemaVersion: 1, recordingID: localEnvelope.id, transcriptID: UUID(),
            sourceAudio: localEnvelope.audio, sourceTranscriptID: localEnvelope.transcript?.id, localeIdentifier: "pt-BR",
            engineVersion: "Fixture", duration: duration, chunks: [localEnvelope.transcript!.segments], isComplete: true)
        let sent = await library.sendTranscription(localCheckpoint)
        precondition(!sent && library.deliveryMessage(for: localCheckpoint)?.contains("automaticamente") == true)
        let recorder = MacRecordingController(store: store, permission: { preconditionFailure("Não pode pedir microfone") })
        recorder.libraryMaintenanceActive = true; await recorder.start()
        precondition(!recorder.hasSession && recorder.errorMessage != nil)
        let controller = MacLibraryRestoreController(stagingRoot: stageRoot)
        controller.prepare(zip, store: changedStore, known: [], capture: { false })
        while controller.isWorking { try await Task.sleep(for: .milliseconds(10)) }
        precondition(controller.plan?.items.count == 1)
        controller.restore(UUID(), library: library, recording: recorder) // confirmação antiga é ignorada
        precondition(!controller.isWorking)
        controller.discard(); precondition(controller.plan == nil)
        controller.prepare(zip, store: changedStore, known: [], capture: { false }); controller.cancel()
        while controller.isWorking { try await Task.sleep(for: .milliseconds(10)) }
        precondition(controller.plan == nil)
        // Fluxo de confirmação real do controller, sem áudio/nuvem pessoais.
        let controllerStore = MacLocalRecordingStore(root: root.appendingPathComponent("Controller"))
        let controllerLibrary = CloudLibraryViewModel(importer: cloud, cache: MacLibraryCache(root: root.appendingPathComponent("ControllerCache")),
            deletionJournal: RecordingDeletionJournal(root: root.appendingPathComponent("ControllerDeletion")),
            deletionPurger: MacRecordingDeletionPurger(root: root.appendingPathComponent("ControllerPurge")), localRecordingStore: controllerStore)
        let controllerRecorder = MacRecordingController(store: controllerStore, permission: { false })
        controller.prepare(zip, store: controllerStore, known: [], capture: { false })
        while controller.isWorking { try await Task.sleep(for: .milliseconds(10)) }
        let confirmed = controller.plan!.id
        controller.restore(confirmed, library: controllerLibrary, recording: controllerRecorder)
        precondition(controllerRecorder.libraryMaintenanceActive)
        while controller.isWorking { try await Task.sleep(for: .milliseconds(10)) }
        precondition(controllerLibrary.recordings.count == 1 && !controllerRecorder.libraryMaintenanceActive && controller.plan == nil)
        precondition(controller.message?.contains("restaurada") == true)
        try await renders(plan)
        print("PASS: restauração Mac com áudio/nome/resultados; IDs/vínculos; deduplicação por origem e hash; biblioteca alterada; rollback; recuperação de lote invisível; sem sobrescrita; histórico reexportável; zero uploads; bloqueio de microfone; revisão/cancelamento/confirmacao antiga; quatro renders. Somente fixtures locais.")
    }
    nonisolated static func tone(_ url: URL) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100)!; buffer.frameLength = 44_100
        for index in 0..<44_100 { buffer.floatChannelData![0][index] = Float(sin(Double(index) * 2 * .pi * 440 / 44_100) * 0.2) }
        let file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 96_000])
        try file.write(from: buffer)
    }
    nonisolated static func log(_ value: String) throws { try FileHandle.standardError.write(contentsOf: Data("CHECK: \(value)\n".utf8)) }
    nonisolated static func unzip(_ zip: URL, _ entry: String) throws -> Data {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip"); process.arguments = ["-p", zip.path, entry]
        process.standardOutput = pipe; try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile(); process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw LibraryBackupError.integrity }
        return data
    }
    @MainActor static func renders(_ plan: MacLibraryRestorePlan) async throws {
        let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("build/mac-library-restore-review")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for scheme in [ColorScheme.light, .dark] {
            for width in [560.0, 800.0] {
                let view = Form { MacLibraryRestoreReview(plan: plan, restore: { preconditionFailure() }) }
                    .formStyle(.grouped).environment(\.colorScheme, scheme).environment(\.locale, Locale(identifier: "pt_BR"))
                    .frame(width: width, height: 950).background(Color(nsColor: .windowBackgroundColor))
                let host = NSHostingView(rootView: view); host.sizingOptions = []
                let window = NSWindow(contentRect: CGRect(x: -20_000, y: -20_000, width: width, height: 950), styleMask: [.borderless], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false; window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                window.contentView = host; host.frame = CGRect(x: 0, y: 0, width: width, height: 950)
                host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(150)); host.layoutSubtreeIfNeeded()
                guard let image = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw LibraryBackupError.invalid }
                host.cacheDisplay(in: host.bounds, to: image)
                guard let png = image.representation(using: .png, properties: [:]), png.count > 1_000 else { throw LibraryBackupError.invalid }
                try png.write(to: output.appendingPathComponent("restore-\(scheme)-\(Int(width)).png"), options: .atomic)
                window.close()
            }
        }
    }
}
