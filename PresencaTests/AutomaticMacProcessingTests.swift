import CloudKit
import Foundation
import SwiftData
import Testing
@testable import Prometheus

private actor AutomaticWorkDatabase: RecordingDeletionDatabase {
    let root: URL
    private var records: [CKRecord.ID: CKRecord] = [:]
    private var conflictOnce = false
    private var stealOnResult = false
    init(root: URL) { self.root = root }
    func install(_ record: CKRecord) { records[record.recordID] = record.copy() as? CKRecord }
    func conflictNextSave() { conflictOnce = true }
    func stealWhenSavingResult() { stealOnResult = true }
    func record(_ id: CKRecord.ID) throws -> CKRecord {
        guard let value = records[id] else { throw CKError(.unknownItem) }
        return value.copy() as! CKRecord
    }
    func saveUnchanged(_ record: CKRecord) throws {
        if conflictOnce { conflictOnce = false; throw CKError(.serverRecordChanged) }
        if let previous = records[record.recordID], previous["fixtureVersion"] as? Int != record["fixtureVersion"] as? Int {
            throw CKError(.serverRecordChanged)
        }
        let saved = record.copy() as! CKRecord
        saved["fixtureVersion"] = ((saved["fixtureVersion"] as? Int) ?? 0) + 1 as NSNumber
        if let source = (saved["transcription"] as? CKAsset)?.fileURL {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let preserved = root.appendingPathComponent(UUID().uuidString + ".json")
            try FileManager.default.copyItem(at: source, to: preserved)
            saved["transcription"] = CKAsset(fileURL: preserved)
            if stealOnResult {
                stealOnResult = false
                for (id, value) in records where id.recordName.hasPrefix("processing-") || id.recordName.hasPrefix("enrichment-") {
                    let changed = value.copy() as! CKRecord
                    var lease = try JSONDecoder.prometheusCloudDecoder.decode(CloudMacWorkLease.self, from: changed["lease"] as! Data)
                    lease = .init(recordingID: lease.recordingID, workKey: lease.workKey, owner: UUID(), token: UUID(), expiresAt: .now.addingTimeInterval(90))
                    changed["lease"] = try JSONEncoder.prometheusCloudEncoder.encode(lease) as NSData
                    changed["fixtureVersion"] = ((changed["fixtureVersion"] as? Int) ?? 0) + 1 as NSNumber
                    records[id] = changed
                }
            }
        }
        records[record.recordID] = saved
    }
    func remove(_ id: CKRecord.ID) { records.removeValue(forKey: id) }
    func has(_ id: CKRecord.ID) -> Bool { records[id] != nil }
}

private actor AutomaticPhoneTransport: PhoneCloudRecordingTransport {
    let result: CloudMacTranscription
    init(result: CloudMacTranscription) { self.result = result }
    func automaticMacResult(for envelope: CloudRecordingEnvelope) -> CloudMacTranscription? { result }
    func upload(_ plan: CloudRecordingTransferPlan) {}
    func uploadMetadata(_ envelope: CloudRecordingEnvelope) {}
    func macRefinement(for id: UUID) -> CloudMacRefinement? { nil }
    func macSpeakerEdits(for id: UUID) -> CloudMacSpeakerEdits? { nil }
    func macTranscription(for id: UUID) -> CloudMacTranscription? { nil }
    func isDeleted(_ id: UUID) -> Bool { false }
    func delete(_ entry: RecordingDeletionEntry) {}
}

@MainActor struct AutomaticMacProcessingTests {
    @Test func onlySupportedExplicitInitialRequestsAreEligible() throws {
        let fixture = fixture()
        let envelope = fixture.envelope
        let now = Date()
        let key = try #require(envelope.automaticWorkKey(now: now))
        var changed = envelope
        changed.macWorkRequest = nil
        #expect(changed.automaticWorkKey(now: now) == nil)
        for schedule in ["manual", "future", "", "Automatic"] {
            changed = envelope
            changed.macWorkRequest = .init(id: envelope.macWorkRequest!.id,
                requestedAt: envelope.macWorkRequest!.requestedAt, fallbackAt: envelope.macWorkRequest!.fallbackAt,
                profile: "balanced", schedule: schedule)
            #expect(changed.automaticWorkKey(now: now) == nil)
        }
        for schedule in ["whenCharging", "wifiAndCharging"] {
            changed = envelope
            changed.macWorkRequest = .init(id: envelope.macWorkRequest!.id,
                requestedAt: envelope.macWorkRequest!.requestedAt, fallbackAt: envelope.macWorkRequest!.fallbackAt,
                profile: "balanced", schedule: schedule)
            #expect(changed.automaticWorkKey(now: now) != nil)
            #expect(changed.automaticWorkKey(now: now) != key)
            #expect(changed.automaticWorkKey(now: envelope.macWorkRequest!.fallbackAt) == nil)
        }
        changed = envelope; changed.originDevice = "mac"
        #expect(changed.automaticWorkKey(now: now) == nil)
        changed = envelope; changed.macWorkRequest?.languageIdentifier = "en-US"
        #expect(changed.automaticWorkKey(now: now) != key)
        #expect(envelope.automaticWorkKey(now: envelope.macWorkRequest!.fallbackAt) == nil)
        let encoded = try JSONEncoder.prometheusCloudEncoder.encode(envelope)
        let decoded = try JSONDecoder.prometheusCloudDecoder.decode(CloudRecordingEnvelope.self, from: encoded)
        #expect(decoded.automaticWorkKey(now: now) == key) // canonical dates
    }

    @Test func macScheduleRequiresRequestedConditionsAndFailsClosed() {
        #expect(CloudMacWorkSchedule(rawValue: "manual") == nil)
        #expect(CloudMacWorkSchedule(rawValue: "future") == nil)
        for power in [false, true] {
            for wifi in [false, true] {
                #expect(CloudMacWorkSchedule.automatic.permits(externalPower: power, wifi: wifi))
                #expect(CloudMacWorkSchedule.whenCharging.permits(externalPower: power, wifi: wifi) == power)
                #expect(CloudMacWorkSchedule.wifiAndCharging.permits(externalPower: power, wifi: wifi) == (power && wifi))
            }
        }
    }

    @Test func claimIsExclusiveExpiresAndRejectsOldOwner() async throws {
        let fixture = fixture(); let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let db = AutomaticWorkDatabase(root: root)
        await db.install(try parent(fixture.envelope))
        let service = CloudAutomaticProcessingStore(store: db)
        let now = Date()
        let owner = UUID()
        let first = try #require(await service.acquire(fixture.envelope, owner: owner, now: now))
        #expect(try await service.acquire(fixture.envelope, owner: UUID(), now: now) == nil)
        let second = try #require(await service.acquire(fixture.envelope, owner: UUID(), now: now.addingTimeInterval(91)))
        #expect(first.token != second.token)
        do { _ = try await service.renew(first, envelope: fixture.envelope, now: now.addingTimeInterval(92)); Issue.record("Renovou posse antiga") }
        catch {}
        await service.release(first)
        #expect(try await service.acquire(fixture.envelope, owner: UUID(), now: now.addingTimeInterval(93)) == nil)
    }

    @Test func conflictsRetryAndCompletedResultIsDurableAndNotReprocessed() async throws {
        let fixture = fixture(); let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let db = AutomaticWorkDatabase(root: root)
        await db.install(try parent(fixture.envelope))
        await db.conflictNextSave()
        let service = CloudAutomaticProcessingStore(store: db)
        let lease = try #require(await service.acquire(fixture.envelope, owner: UUID()))
        let renewed = try await service.renew(lease, envelope: fixture.envelope)
        try await service.complete(renewed, envelope: fixture.envelope, result: fixture.result)
        let reopened = CloudAutomaticProcessingStore(store: db)
        #expect(try await reopened.completedResult(for: fixture.envelope)?.id == fixture.result.id)
        #expect(try await reopened.acquire(fixture.envelope, owner: UUID()) == nil)
        let deletion = CloudRecordingDeletionTransport(store: db)
        try await deletion.delete(.init(recordingID: fixture.envelope.recordingID, deletedAt: .now, artifactNames: [], localAudioPath: nil))
        let name = "automatic-transcription-\(fixture.envelope.recordingID.uuidString.lowercased())-\(lease.token.uuidString.lowercased())"
        #expect(await !db.has(.init(recordName: name)))
        #expect(await !db.has(CloudAutomaticProcessingStore.claimID(fixture.envelope.recordingID)))
    }

    @Test func racingMacsCannotBothAcquireAndLeaseNeverExtendsFallback() async throws {
        let fixture = fixture(); let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let db = AutomaticWorkDatabase(root: root)
        await db.install(try parent(fixture.envelope))
        let first = CloudAutomaticProcessingStore(store: db)
        let second = CloudAutomaticProcessingStore(store: db)
        async let a = first.acquire(fixture.envelope, owner: UUID())
        async let b = second.acquire(fixture.envelope, owner: UUID())
        let values = try await [a, b].compactMap { $0 }
        #expect(values.count == 1)
        let deadline = fixture.envelope.macWorkRequest!.fallbackAt
        let nearDeadline = try #require(await first.acquire(fixture.envelope, owner: UUID(), now: deadline.addingTimeInterval(-1)))
        #expect(nearDeadline.expiresAt == deadline)
        do { _ = try await first.renew(nearDeadline, envelope: fixture.envelope, now: deadline); Issue.record("Estendeu o fallback") }
        catch {}
        let container = try ModelContainer(for: Recording.self, AudioAsset.self, Transcript.self, TranscriptSegment.self,
            Speaker.self, MeetingAnalysis.self, AnalysisItem.self, ProcessingJob.self, ProcessingResult.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        let context = ModelContext(container)
        let recording = Recording(title: "Fallback", duration: 1, originalAudioPath: "/tmp/not-real.m4a")
        let job = ProcessingJob(recording: recording, profile: .balanced, shouldPreferMac: true)
        job.fallbackAfter = deadline
        recording.processingJobs.append(job); context.insert(recording); context.insert(job); try context.save()
        ProcessingCoordinator().refreshFallbacks(for: recording, in: context, now: deadline)
        #expect(job.state == .queued)
    }

    @Test func changedRequestDeletionAndLostClaimCannotPublishReadableResult() async throws {
        for mode in ["changed", "deleted", "stolen"] {
            let fixture = fixture(); let root = temporaryRoot()
            defer { try? FileManager.default.removeItem(at: root) }
            let db = AutomaticWorkDatabase(root: root)
            await db.install(try parent(fixture.envelope))
            let service = CloudAutomaticProcessingStore(store: db)
            let lease = try #require(await service.acquire(fixture.envelope, owner: UUID()))
            if mode == "stolen" { await db.stealWhenSavingResult() }
            else {
                let changed = try parent(fixture.envelope)
                if mode == "deleted" { changed["deletedAt"] = Date() as NSDate }
                else {
                    var envelope = fixture.envelope; envelope.macWorkRequest = nil
                    changed["envelope"] = try JSONEncoder.prometheusCloudEncoder.encode(envelope) as NSData
                }
                await db.install(changed)
            }
            do { try await service.complete(lease, envelope: fixture.envelope, result: fixture.result); Issue.record("Publicou pedido obsoleto \(mode)") }
            catch {}
            if mode == "stolen" { #expect(try await service.completedResult(for: fixture.envelope) == nil) }
        }
    }

    @Test func phoneReceivesAutomaticTextWithoutReplacingOriginalAndStopsWaitingJob() async throws {
        let root = temporaryRoot()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let audioURL = root.appendingPathComponent("source.m4a")
        try Data("synthetic immutable original".utf8).write(to: audioURL)
        let container = try ModelContainer(for: Recording.self, AudioAsset.self, Transcript.self, TranscriptSegment.self,
            Speaker.self, MeetingAnalysis.self, AnalysisItem.self, ProcessingJob.self, ProcessingResult.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        let context = ModelContext(container)
        let recording = Recording(title: "Pedido explícito", duration: 3, originalAudioPath: audioURL.path)
        recording.audioAsset = AudioAsset(relativeFilePath: audioURL.path, fileSize: 28, duration: 3,
            checksum: RecordingFileManager.checksum(of: audioURL))
        let job = ProcessingJob(recording: recording, profile: .efficient, shouldPreferMac: true)
        recording.processingJobs.append(job); context.insert(recording); context.insert(job); try context.save()
        let plan = try CloudRecordingTransferPlanner.plan(for: recording)
        let text = CloudTranscript(id: UUID(), languageIdentifier: "pt-BR", engine: "Mac", engineVersion: "fixture",
            text: "Texto transcrito automaticamente no Mac.", segments: [
                .init(id: UUID(), startTime: 0, endTime: 3, text: "Texto transcrito automaticamente no Mac.", speakerID: nil, confidence: 1)
            ])
        let result = CloudMacTranscription(schemaVersion: 2, recordingID: recording.id, sourceTranscriptID: nil,
            sourceAudio: plan.envelope.audio, createdAt: .now, transcript: text)
        let sync = CloudRecordingSyncCoordinator(transport: AutomaticPhoneTransport(result: result),
            deletionJournal: RecordingDeletionJournal(root: root.appendingPathComponent("deletions")))
        await sync.syncIfNeeded(recording: recording, in: context, enabled: true)
        #expect(job.state == .completed)
        #expect(MeetingVersionSelection.resolve(recording).transcript?.id == text.id)
        #expect(recording.transcripts.isEmpty && recording.activeResultID == nil)
        #expect(recording.processingJobs.flatMap(\.results).first?.profile == .efficient)
        #expect(try Data(contentsOf: audioURL) == Data("synthetic immutable original".utf8))
        let count = recording.processingJobs.count
        await sync.syncIfNeeded(recording: recording, in: context, enabled: true)
        #expect(recording.processingJobs.count == count)
    }

    @Test func enrichmentHasIndependentLeaseDurableResultAndDeletionCleanup() async throws {
        let fixture = fixture(); let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let db = AutomaticWorkDatabase(root: root)
        await db.install(try parent(fixture.envelope))
        let initial = CloudAutomaticProcessingStore(store: db)
        let enrichment = CloudAutomaticProcessingStore(store: db, enrichment: true)
        #expect(try await enrichment.acquire(fixture.envelope, owner: UUID()) == nil)
        let first = try #require(await initial.acquire(fixture.envelope, owner: UUID()))
        try await initial.complete(first, envelope: fixture.envelope, result: fixture.result)
        let second = try #require(await enrichment.acquire(fixture.envelope, owner: UUID()))
        #expect(second.workKey != first.workKey)
        #expect(try await enrichment.acquire(fixture.envelope, owner: UUID()) == nil)
        var enriched = fixture.result
        enriched = .init(schemaVersion: 3, recordingID: enriched.recordingID, sourceTranscriptID: nil,
            sourceAudio: enriched.sourceAudio, createdAt: .now, transcript: enriched.transcript,
            analysis: .init(id: UUID(), summary: "Resumo com evidência preservada", items: []), speakers: [])
        try await enrichment.complete(second, envelope: fixture.envelope, result: enriched)
        let reopened = CloudAutomaticProcessingStore(store: db, enrichment: true)
        #expect(try await reopened.completedResult(for: fixture.envelope)?.revisionID == enriched.revisionID)
        #expect(try await reopened.acquire(fixture.envelope, owner: UUID()) == nil)
        #expect(try await initial.completedResult(for: fixture.envelope)?.analysis == nil)
        try await CloudRecordingDeletionTransport(store: db).delete(.init(recordingID: fixture.envelope.recordingID,
            deletedAt: .now, artifactNames: [], localAudioPath: nil))
        let name = "automatic-enrichment-\(fixture.envelope.recordingID.uuidString.lowercased())-\(second.token.uuidString.lowercased())"
        #expect(await !db.has(.init(recordName: name)))
        #expect(await !db.has(.init(recordName: "enrichment-\(fixture.envelope.recordingID.uuidString.lowercased())")))
    }

    @Test func fallbackPreservesAuthorizationAndEnrichmentDoesNotExtendInitialDeadline() async throws {
        let fixture = fixture()
        let recording = Recording(title: "Fallback", duration: 3, originalAudioPath: "/tmp/synthetic.m4a")
        let job = ProcessingJob(recording: recording, profile: .balanced, shouldPreferMac: true)
        job.createdAt = .now.addingTimeInterval(-3_600)
        job.fallbackAfter = job.createdAt.addingTimeInterval(1_800)
        job.stateRaw = JobState.completed.rawValue
        recording.processingJobs.append(job)
        let transcript = Transcript(languageIdentifier: "pt-BR", engine: "fixture", engineVersion: "1", text: "Texto inicial")
        transcript.segments.append(TranscriptSegment(startTime: 0, endTime: 3, text: "Texto inicial"))
        recording.transcripts.append(transcript)
        let envelope = CloudRecordingEnvelope(recording: recording, audio: fixture.envelope.audio)
        #expect(envelope.macWorkRequest?.id == job.id)
        #expect(envelope.automaticWorkKey(now: .now) == nil)
        let key = try #require(envelope.enrichmentWorkKey())
        #expect(envelope.enrichmentWorkKey() == key)
        let root = temporaryRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let db = AutomaticWorkDatabase(root: root)
        await db.install(try parent(envelope))
        let service = CloudAutomaticProcessingStore(store: db, enrichment: true)
        let lease = try #require(await service.acquire(envelope, owner: UUID()))
        #expect(lease.expiresAt > job.fallbackAfter!)
        let enriched = CloudMacTranscription(schemaVersion: 3, recordingID: recording.id, sourceTranscriptID: transcript.id,
            sourceAudio: envelope.audio, createdAt: .now, transcript: fixture.result.transcript,
            analysis: .init(id: UUID(), summary: "Refinado", items: []), speakers: [])
        // Mesmo ID de origem com conteúdo editado também invalida a posse.
        transcript.text = "Texto alterado"
        let changed = CloudRecordingEnvelope(recording: recording, audio: fixture.envelope.audio)
        #expect(changed.enrichmentWorkKey() != key)
        await db.install(try parent(changed))
        do { try await service.complete(lease, envelope: envelope, result: enriched); Issue.record("Publicou origem obsoleta") }
        catch {}
        #expect(job.fallbackAfter == job.createdAt.addingTimeInterval(1_800))
    }

    private func temporaryRoot() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("auto-work-\(UUID())") }
    private func parent(_ envelope: CloudRecordingEnvelope) throws -> CKRecord {
        let value = CKRecord(recordType: "PrometheusRecording", recordID: CloudRecordingDeletionTransport.parentID(envelope.recordingID))
        value["envelope"] = try JSONEncoder.prometheusCloudEncoder.encode(envelope) as NSData
        return value
    }
    private func fixture() -> (envelope: CloudRecordingEnvelope, result: CloudMacTranscription) {
        let now = Date()
        let recording = Recording(title: "Sintética", duration: 3, originalAudioPath: "/tmp/synthetic.m4a")
        let checksum = String(repeating: "a", count: 64)
        let audio = CloudAudioDescriptor(format: "m4a", totalBytes: 100, duration: 3, checksum: checksum,
            artifacts: [.init(remoteName: "audio.m4a", checksum: checksum, byteCount: 100)])
        var envelope = CloudRecordingEnvelope(recording: recording, audio: audio)
        envelope.macWorkRequest = .init(id: UUID(), requestedAt: now, fallbackAt: now.addingTimeInterval(1_800), profile: "balanced", schedule: "automatic")
        let text = CloudTranscript(id: UUID(), languageIdentifier: "pt-BR", engine: "Mac", engineVersion: "fixture",
            text: "Texto de teste automático.", segments: [.init(id: UUID(), startTime: 0, endTime: 3, text: "Texto de teste automático.", speakerID: nil, confidence: 1)])
        return (envelope, .init(schemaVersion: 2, recordingID: recording.id, sourceTranscriptID: nil,
            sourceAudio: audio, createdAt: now, transcript: text))
    }
}
