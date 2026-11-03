import AVFAudio
import Foundation
import SwiftData
import Testing
@testable import Prometheus

private actor TransferDownloadGate {
    private(set) var entered = false
    func begin() { entered = true }
}

@MainActor struct LibraryRestoreTransferTests {
    struct Fixture: Sendable {
        let root: URL
        let offer: LibraryRestoreTransferOffer
        var support: URL { root.appendingPathComponent("Support", isDirectory: true) }
        var staging: URL { root.appendingPathComponent("LibraryRestoreStaging", isDirectory: true) }
        func remove() { try? FileManager.default.removeItem(at: root) }
        func receive(corrupt: String? = nil) async throws -> VerifiedLibraryRestoreTransfer {
            try await LibraryRestoreTransferReceiver.receive(offer.manifest, beneath: staging) { artifact, target in
                if artifact.remoteName == corrupt { try Data([1, 2, 3]).write(to: target); return }
                if artifact.remoteName == offer.manifest.document.remoteName {
                    try offer.documentData.write(to: target, options: .withoutOverwriting)
                } else {
                    let file = try #require(offer.files.first(where: { $0.artifact == artifact }))
                    try FileManager.default.copyItem(at: file.source, to: target)
                }
            }
        }
    }
    func container() throws -> ModelContainer {
        try ModelContainer(for: Recording.self, AudioAsset.self, Transcript.self, TranscriptSegment.self,
            Speaker.self, MeetingAnalysis.self, AnalysisItem.self, ProcessingJob.self, ProcessingResult.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
    }
    func fixture(parts: Bool = false, originals: Bool = false) throws -> Fixture {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent("restored-transfer-test-\(UUID())", isDirectory: true)
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        let audio = root.appendingPathComponent("audio.m4a")
        do {
            let file = try AVAudioFile(forWriting: audio, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 32_000])
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 16_000))
            buffer.frameLength = 16_000
            let values = try #require(buffer.floatChannelData?[0])
            for index in 0..<16_000 { values[index] = sin(Float(index) * 0.15) * 0.1 }
            try file.write(from: buffer)
        }
        let primary = try LibraryRestoreTransferFiles.describe(audio, name: "audio.m4a", beneath: root)
        let descriptor = CloudAudioDescriptor(format: "m4a", totalBytes: primary.byteCount, duration: 1,
            checksum: primary.checksum, artifacts: [primary])
        let speaker = CloudSpeaker(id: UUID(), displayName: "Ana", localLabel: "Voz 1", manuallyAdjusted: true)
        let transcript = CloudTranscript(id: UUID(), languageIdentifier: "pt-BR", engine: "Fixture", engineVersion: "1",
            text: "Vamos revisar o relatório.", segments: [.init(id: UUID(), startTime: 0, endTime: 1,
                text: "Vamos revisar o relatório.", speakerID: speaker.id, confidence: 0.9)])
        let analysis = CloudMeetingAnalysis(id: UUID(), summary: "Revisão do relatório.", items: [.init(id: UUID(), kind: "keyPoint",
            text: "Revisar relatório", sourceTimestamp: 0, assignee: nil, dueDate: nil)])
        let document = LibraryBackupDocument(recordingID: UUID(), title: "Transferência sintética", createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            startedAt: nil, endedAt: nil, duration: 1, timeZoneIdentifier: "America/Sao_Paulo", notes: "Nota preservada",
            transcripts: [transcript], speakers: [speaker], analyses: [.init(sourceTranscriptID: transcript.id, createdAt: nil, engineVersion: nil, value: analysis)],
            results: [.init(id: UUID(), createdAt: Date(timeIntervalSince1970: 1_700_000_000), kind: "initial", sourceTranscriptID: transcript.id,
                transcript: transcript.text, summary: analysis.summary, profile: "balanced")], selectedTranscriptID: transcript.id)
        var files: [LibraryRestoreTransferOffer.File] = [.init(artifact: primary, source: audio, allowedRoot: root)]
        if parts {
            let folder = root.appendingPathComponent("parts", isDirectory: true)
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            let name = "part-\(UUID().uuidString).m4a"
            try manager.copyItem(at: audio, to: folder.appendingPathComponent(name))
            try M4AContinuationManifest(sessionID: UUID(), createdAt: .now, partNames: [name], events: []).write(folder)
            for name in [name, M4AContinuationManifest.fileName] {
                let source = folder.appendingPathComponent(name)
                files.append(.init(artifact: try LibraryRestoreTransferFiles.describe(source, name: "parts/\(name)", beneath: root), source: source, allowedRoot: root))
            }
        }
        if originals {
            let folder = root.appendingPathComponent("originals")
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            let source = folder.appendingPathComponent("online-sources.mov")
            try Data([1, 9, 7, 4]).write(to: source)
            let artifact = try LibraryRestoreTransferFiles.describe(source, name: "originals/online-sources.mov", beneath: root)
            files.append(.init(artifact: artifact, source: source, allowedRoot: root))
        }
        return .init(root: root, offer: try LibraryRestoreTransferPlanner.prepare(document: document, audio: descriptor, files: files))
    }
    @Test func originalTracksSurviveCloudReceptionAndPhoneBackup() async throws {
        let fixture = try fixture(originals: true); defer { fixture.remove() }
        #expect(fixture.offer.manifest.schemaVersion == 2)
        let verified = try await fixture.receive()
        let owner = try container(), context = owner.mainContext
        #expect(try await PhoneLibraryRestoreTransfer.adopt(verified, in: context, support: fixture.support, captureIsActive: { false }) == 1)
        let recording = try #require(context.fetch(FetchDescriptor<Recording>()).first)
        let source = recording.originalAudioURL.appendingPathExtension("originals").appendingPathComponent("online-sources.mov")
        #expect(try Data(contentsOf: source) == Data([1, 9, 7, 4]))
        let backup = try #require(PhoneLibraryBackup.inputs(recordings: [recording], includeAudio: true,
            supportRoot: fixture.support).first)
        #expect(backup.audio.contains { $0.relativeName == "originals/online-sources.mov" })
        let zip = try LibraryBackupBuilder.build([backup], includeAudio: true, sourceDevice: "Fixture", root: fixture.root.appendingPathComponent("exports"))
        #expect(try LibraryBackupInspector.inspect(zip).includesAudio)
    }
    @Test func roundTripConservesIdentityAndRetriesDoNotOverwriteEdits() async throws {
        let fixture = try fixture(parts: true); defer { fixture.remove() }
        let verified = try await fixture.receive()
        let document = try #require(verified.stage.documents.first)
        let owner = try container(), context = owner.mainContext
        #expect(try await PhoneLibraryRestoreTransfer.adopt(verified, in: context, support: fixture.support, captureIsActive: { false }) == 1)
        let recording = try #require(context.fetch(FetchDescriptor<Recording>()).first)
        #expect(recording.id == document.recordingID && recording.transcripts[0].id == document.transcripts[0].id)
        #expect(recording.speakers[0].id == document.speakers[0].id && recording.speakers[0].displayName == "Ana")
        #expect(recording.transcripts[0].segments[0].speakerID == recording.speakers[0].id)
        #expect(recording.analyses[0].sourceTranscriptID == recording.transcripts[0].id)
        #expect(recording.processingJobs[0].results[0].id == document.results[0].id)
        #expect(recording.processingJobs[0].pipelineVersion == TranscriptionPipelineVersion.restoredLibrary)
        #expect(FileManager.default.fileExists(atPath: recording.originalAudioURL.appendingPathExtension("parts").path))
        let receivedAudio = try Data(contentsOf: recording.originalAudioURL)
        let originalAudio = try Data(contentsOf: fixture.offer.files[0].source)
        #expect(receivedAudio == originalAudio)
        recording.title = "Edição posterior no iPhone"; recording.notes = "Nota local nova"; try context.save()
        #expect(try await PhoneLibraryRestoreTransfer.adopt(verified, in: context, support: fixture.support, captureIsActive: { false }) == 0)
        #expect(recording.title == "Edição posterior no iPhone" && recording.notes == "Nota local nova")
        #expect(try context.fetchCount(FetchDescriptor<Recording>()) == 1)
        try verified.stage.discard(beneath: fixture.staging)
    }
    @Test(arguments: ["audio.m4a", "restored-backup.json"]) func badArtifactIsRejectedAndStageIsRemoved(name: String) async throws {
        let fixture = try fixture(); defer { fixture.remove() }
        do { _ = try await fixture.receive(corrupt: name); Issue.record("Aceitou arquivo corrupto") }
        catch {}
        #expect((try? FileManager.default.contentsOfDirectory(atPath: fixture.staging.path).count) == 0)
    }
    @Test func snapshotRevisionIsStableAndUnknownProtocolIsRejectedBeforeDownload() async throws {
        let fixture = try fixture(); defer { fixture.remove() }
        let manifest = fixture.offer.manifest
        let data = try JSONEncoder.prometheusCloudEncoder.encode(manifest)
        let decoded = try JSONDecoder.prometheusCloudDecoder.decode(LibraryRestoreTransferManifest.self, from: data)
        #expect(try decoded.revisionID == manifest.revisionID)
        #expect(!String(decoding: data, as: UTF8.self).contains(fixture.root.path))
        var future = decoded; future.schemaVersion = 2
        do {
            _ = try await LibraryRestoreTransferReceiver.receive(future, beneath: fixture.staging) { _, _ in Issue.record("Não deveria baixar") }
            Issue.record("Aceitou protocolo desconhecido")
        } catch LibraryRestoreTransferError.unsupported {}
    }
    @Test func corruptionAfterVerificationNeverReachesTheDatabase() async throws {
        let fixture = try fixture(); defer { fixture.remove() }
        let received = try await fixture.receive()
        let audio = received.stage.directory.appendingPathComponent("recordings/\(received.manifest.recordingID.uuidString.lowercased())/audio.m4a")
        try Data([9, 8, 7]).write(to: audio)
        let owner = try container()
        do {
            _ = try await PhoneLibraryRestoreTransfer.adopt(received, in: owner.mainContext, support: fixture.support, captureIsActive: { false })
            Issue.record("Importou arquivo modificado")
        } catch {}
        #expect(try owner.mainContext.fetchCount(FetchDescriptor<Recording>()) == 0)
    }
    @Test func saveFailureDoesNotLeaveAVisibleMeetingOrOriginal() async throws {
        let fixture = try fixture(); defer { fixture.remove() }
        let received = try await fixture.receive(), owner = try container()
        do {
            _ = try await PhoneLibraryRestoreTransfer.adopt(received, in: owner.mainContext, support: fixture.support,
                captureIsActive: { false }, beforeSave: { throw LibraryRestoreTransferError.conflict })
            Issue.record("Ignorou erro de save")
        } catch LibraryRestoreTransferError.conflict {}
        #expect(try owner.mainContext.fetchCount(FetchDescriptor<Recording>()) == 0)
        let path = PhoneLibraryRestore.audioRoot(fixture.support).appendingPathComponent("restored-\(received.manifest.recordingID.uuidString.lowercased()).m4a")
        #expect(!FileManager.default.fileExists(atPath: path.path))
    }
    @Test func sameIDWithAnotherOriginIsNotOverwritten() async throws {
        let fixture = try fixture(); defer { fixture.remove() }
        let received = try await fixture.receive(), owner = try container(), context = owner.mainContext
        let existing = Recording(title: "Não modificar", duration: 1, originalAudioPath: "")
        existing.id = received.manifest.recordingID; context.insert(existing); try context.save()
        do {
            _ = try await PhoneLibraryRestoreTransfer.adopt(received, in: context, support: fixture.support, captureIsActive: { false })
            Issue.record("Sobrescreveu identidade existente")
        } catch LibraryRestoreTransferError.conflict {}
        let count = try context.fetchCount(FetchDescriptor<Recording>())
        #expect(existing.title == "Não modificar" && count == 1)
    }
    @Test func captureAndPendingEditsBlockAdoption() async throws {
        let fixture = try fixture(); defer { fixture.remove() }
        let received = try await fixture.receive(), owner = try container(), context = owner.mainContext
        do {
            _ = try await PhoneLibraryRestoreTransfer.adopt(received, in: context, support: fixture.support, captureIsActive: { true })
            Issue.record("Importou durante gravação")
        } catch LibraryRestoreError.busy {}
        let existing = Recording(title: "Edição pendente", duration: 1, originalAudioPath: ""); context.insert(existing)
        do {
            _ = try await PhoneLibraryRestoreTransfer.adopt(received, in: context, support: fixture.support, captureIsActive: { false })
            Issue.record("Descartou edição pendente")
        } catch LibraryRestoreError.pendingEdits {}
        #expect(context.hasChanges && existing.title == "Edição pendente")
    }
    @Test func cancellationCleansOnlyItsNewStage() async throws {
        let fixture = try fixture(); defer { fixture.remove() }
        let gate = TransferDownloadGate()
        let task = Task {
            try await LibraryRestoreTransferReceiver.receive(fixture.offer.manifest, beneath: fixture.staging) { _, _ in
                await gate.begin()
                try await Task.sleep(for: .seconds(10))
            }
        }
        for _ in 0..<100 {
            if await gate.entered { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await gate.entered)
        task.cancel()
        do { _ = try await task.value; Issue.record("Ignorou cancelamento") } catch is CancellationError {}
        #expect((try? FileManager.default.contentsOfDirectory(atPath: fixture.staging.path).count) ?? 0 == 0)
        #expect(FileManager.default.fileExists(atPath: fixture.offer.files[0].source.path))
    }
    @Test(arguments: ["traversal", "checksum", "size", "missingIndex", "partial", "speaker", "selection"])
    func invalidManifestOrRelationshipsAreRejected(kind: String) throws {
        let fixture = try fixture(); defer { fixture.remove() }
        let original = fixture.offer.manifest
        var document = try JSONDecoder.prometheusCloudDecoder.decode(LibraryBackupDocument.self, from: fixture.offer.documentData)
        if ["partial", "speaker", "selection"].contains(kind) {
            if kind == "partial" { document.transcriptCompleteness[document.transcripts[0].id.uuidString] = false }
            else {
                var object = try #require(JSONSerialization.jsonObject(with: fixture.offer.documentData) as? [String: Any])
                if kind == "speaker" { object["speakers"] = [] }
                else { object["selectedTranscriptID"] = UUID().uuidString }
                document = try JSONDecoder.prometheusCloudDecoder.decode(LibraryBackupDocument.self, from: JSONSerialization.data(withJSONObject: object))
            }
            #expect(throws: (any Error).self) { try original.validateDocument(document) }
            return
        }
        let parts: [CloudAudioArtifact] = kind == "traversal" || kind == "missingIndex"
            ? [.init(remoteName: kind == "traversal" ? "../escape.m4a" : "parts/part-\(UUID()).m4a", checksum: String(repeating: "a", count: 64), byteCount: 1)] : []
        let metadata = CloudAudioArtifact(remoteName: "restored-backup.json", checksum: kind == "checksum" ? "invalid" : original.document.checksum,
            byteCount: original.document.byteCount)
        let audio = CloudAudioDescriptor(format: "m4a", totalBytes: kind == "size" ? -1 : original.audio.totalBytes,
            duration: original.audio.duration, checksum: original.audio.checksum, artifacts: original.audio.artifacts)
        let invalid = LibraryRestoreTransferManifest(recordingID: original.recordingID, audio: audio, document: metadata, parts: parts)
        #expect(throws: (any Error).self) { try invalid.validate() }
    }
    @Test func sameIdentityWithNewSnapshotDoesNotSilentlyReplaceReceivedHistory() async throws {
        let fixture = try fixture(); defer { fixture.remove() }
        let first = try await fixture.receive(), owner = try container(), context = owner.mainContext
        _ = try await PhoneLibraryRestoreTransfer.adopt(first, in: context, support: fixture.support, captureIsActive: { false })
        var object = try #require(JSONSerialization.jsonObject(with: fixture.offer.documentData) as? [String: Any])
        object["notes"] = "Uma nova revisão do remetente"
        let changed = try JSONDecoder.prometheusCloudDecoder.decode(LibraryBackupDocument.self, from: JSONSerialization.data(withJSONObject: object))
        let offer = try LibraryRestoreTransferPlanner.prepare(document: changed, audio: fixture.offer.manifest.audio, files: fixture.offer.files)
        let next = try await Fixture(root: fixture.root, offer: offer).receive()
        #expect(try first.manifest.revisionID != next.manifest.revisionID)
        do {
            _ = try await PhoneLibraryRestoreTransfer.adopt(next, in: context, support: fixture.support, captureIsActive: { false })
            Issue.record("Substituiu o histórico sem revisão")
        } catch LibraryRestoreTransferError.conflict {}
        let recording = try #require(context.fetch(FetchDescriptor<Recording>()).first)
        #expect(recording.notes == "Nota preservada")
    }
}
