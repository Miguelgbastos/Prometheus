import AVFAudio
import Foundation
import SwiftData
import Testing
@testable import Prometheus

private actor IncomingCaptureTransport: PhoneCloudRecordingTransport {
    var envelopes: [CloudRecordingEnvelope]
    let source: URL
    var online = true
    var deleted = false
    var deleteDuringDownload = false
    var version: CloudMacTranscription?
    var downloads = 0
    var uploads = 0
    init(_ envelope: CloudRecordingEnvelope, source: URL) { envelopes = [envelope]; self.source = source }
    func setOnline(_ online: Bool) { self.online = online }
    func setDeleted(_ value: Bool) { deleted = value }
    func deleteOnDownload() { deleteDuringDownload = true }
    func setVersion(_ value: CloudMacTranscription) { version = value }
    func counts() -> (Int, Int) { (downloads, uploads) }
    func incomingMacRecordings() throws -> [CloudRecordingEnvelope] {
        guard online else { throw URLError(.notConnectedToInternet) }; return envelopes
    }
    func downloadMacAudio(_ envelope: CloudRecordingEnvelope, to destination: URL) throws {
        guard online else { throw URLError(.notConnectedToInternet) }
        downloads += 1
        try FileManager.default.copyItem(at: source, to: destination)
        if deleteDuringDownload { deleted = true }
    }
    func isDeleted(_ id: UUID) -> Bool { deleted }
    func delete(_ entry: RecordingDeletionEntry) { deleted = true }
    func upload(_ plan: CloudRecordingTransferPlan) { uploads += 1 }
    func uploadMetadata(_ envelope: CloudRecordingEnvelope) { uploads += 1 }
    func macRefinement(for id: UUID) -> CloudMacRefinement? { nil }
    func macSpeakerEdits(for id: UUID) -> CloudMacSpeakerEdits? { nil }
    func macTranscription(for id: UUID) -> CloudMacTranscription? { version }
}

@MainActor struct PhoneMacRecordingImportTests {
    @Test func verifiedAudioArrivesOnceAndNeverEchoesBackToMac() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let container = try makeContainer()
        let context = ModelContext(container)
        let transport = IncomingCaptureTransport(fixture.envelope, source: fixture.source)
        let sync = coordinator(transport, root: fixture.root)
        await sync.syncPending(recordings: [], in: context, enabled: false)
        #expect(try context.fetch(FetchDescriptor<Recording>()).isEmpty)
        #expect(await transport.counts().0 == 0)
        await sync.syncPending(recordings: [], in: context, enabled: true)
        let recording = try #require(context.fetch(FetchDescriptor<Recording>()).first)
        #expect(recording.id == fixture.envelope.recordingID)
        #expect(recording.hasOriginalAudio && recording.state == .completed)
        #expect(recording.macOriginEnvelope?.audio == fixture.envelope.audio)
        #expect(try Data(contentsOf: recording.originalAudioURL) == Data(contentsOf: fixture.source))
        #expect(recording.processingJobs.isEmpty) // Receber não dispara IA redundante.
        recording.title = "Título ajustado no iPhone"; recording.notes = "Nota local"; try context.save()
        await sync.syncPending(recordings: [], in: context, enabled: true)
        let reopened = ModelContext(container)
        let records = try reopened.fetch(FetchDescriptor<Recording>())
        #expect(records.count == 1 && records[0].title == "Título ajustado no iPhone" && records[0].notes == "Nota local")
        #expect(await transport.counts().0 == 1)
        #expect(await transport.counts().1 == 0)
        await transport.setOnline(false)
        await sync.syncPending(recordings: records, in: context, enabled: true)
        #expect(recording.hasOriginalAudio)
    }

    @Test func macTranscriptUsesCaptureSourceAndBecomesReadableWithoutPhoneInference() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let container = try makeContainer(); let context = ModelContext(container)
        let transport = IncomingCaptureTransport(fixture.envelope, source: fixture.source)
        let transcript = CloudTranscript(id: UUID(), languageIdentifier: "pt-BR", engine: "Mac", engineVersion: "fixture",
            text: "Esta é a transcrição completa da gravação feita no Mac.", segments: [
                .init(id: UUID(), startTime: 0, endTime: fixture.envelope.duration,
                    text: "Esta é a transcrição completa da gravação feita no Mac.", speakerID: nil, confidence: 1)
            ])
        let version = CloudMacTranscription(schemaVersion: 2, recordingID: fixture.envelope.recordingID,
            sourceTranscriptID: nil, sourceAudio: fixture.envelope.audio, createdAt: Date(timeIntervalSince1970: 500), transcript: transcript)
        await transport.setVersion(version)
        let sync = coordinator(transport, root: fixture.root)
        await sync.syncPending(recordings: [], in: context, enabled: true)
        let recording = try #require(context.fetch(FetchDescriptor<Recording>()).first)
        #expect(recording.transcripts.isEmpty)
        #expect(MeetingVersionSelection.resolve(recording).transcript?.id == transcript.id)
        let preference = recording.preferredTranscriptChoiceData
        await sync.syncPending(recordings: [], in: context, enabled: true)
        #expect(recording.preferredTranscriptChoiceData == preference)
        #expect(recording.processingJobs.flatMap(\.results).count == 1)
        // Uma transcrição opcional do iPhone não muda a identidade de origem
        // do Mac nem faz seu próprio envelope ser publicado por este aparelho.
        let phone = Transcript(languageIdentifier: "pt-BR", engine: "iPhone", engineVersion: "fixture", text: "Versão opcional")
        phone.recording = recording; recording.transcripts.append(phone); context.insert(phone); try context.save()
        #expect(MeetingVersionSelection.resolve(recording).transcript?.id == transcript.id)
        await sync.syncPending(recordings: [], in: context, enabled: true)
        #expect(await transport.counts().1 == 0)
    }

    @Test func deletionDuringDownloadDoesNotAdoptRecording() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let container = try makeContainer(); let context = ModelContext(container)
        let transport = IncomingCaptureTransport(fixture.envelope, source: fixture.source)
        await transport.deleteOnDownload()
        let sync = coordinator(transport, root: fixture.root)
        await sync.receiveMacRecordings(in: context)
        #expect(try context.fetch(FetchDescriptor<Recording>()).isEmpty)
        #expect(sync.deletedRecordingIDs.contains(fixture.envelope.recordingID))
        await sync.receiveMacRecordings(in: context)
        #expect(await transport.counts().0 == 1)
    }

    @Test func corruptDownloadIsNotPublishedAndCanRetryWithoutLosingSource() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let sourceBytes = try Data(contentsOf: fixture.source)
        let container = try makeContainer(); let context = ModelContext(container)
        let transport = IncomingCaptureTransport(fixture.envelope, source: fixture.source)
        let sync = coordinator(transport, root: fixture.root)
        try Data([1, 2, 3]).write(to: fixture.source)
        await sync.receiveMacRecordings(in: context)
        #expect(try context.fetch(FetchDescriptor<Recording>()).isEmpty)
        #expect(sync.latestErrorMessage != nil)
        try sourceBytes.write(to: fixture.source)
        await sync.receiveMacRecordings(in: context)
        #expect(try context.fetch(FetchDescriptor<Recording>()).count == 1)
    }

    @Test func invalidPathsAndChangedIdentityFailClosedWithoutOverwritingLocalAudio() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let data = try JSONEncoder.prometheusCloudEncoder.encode(fixture.envelope)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        for field in ["originDevice", "schemaVersion", "audio", "captureSessionID"] {
            var changed = object
            switch field {
            case "originDevice": changed[field] = "iphone"
            case "schemaVersion": changed[field] = 999
            case "captureSessionID": changed[field] = NSNull()
            default:
                var audio = try #require(changed[field] as? [String: Any])
                var artifact = try #require((audio["artifacts"] as? [[String: Any]])?.first)
                artifact["remoteName"] = "../audio.m4a"; audio["artifacts"] = [artifact]; changed[field] = audio
            }
            let invalid = try JSONDecoder.prometheusCloudDecoder.decode(CloudRecordingEnvelope.self,
                from: JSONSerialization.data(withJSONObject: changed))
            #expect(!invalid.isValidMacCapture)
        }
        let inbox = PhoneMacAudioInbox(root: fixture.root.appendingPathComponent("received"))
        let destination = try await inbox.destination(for: fixture.envelope)
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([9, 9]).write(to: destination)
        do {
            _ = try await inbox.receive(fixture.envelope) { _ in Issue.record("Conflito não deve iniciar novo download") }
            Issue.record("Aceitou original local divergente")
        } catch {}
        #expect(try Data(contentsOf: destination) == Data([9, 9]))
    }

    private func coordinator(_ transport: IncomingCaptureTransport, root: URL) -> CloudRecordingSyncCoordinator {
        CloudRecordingSyncCoordinator(transport: transport,
            deletionJournal: RecordingDeletionJournal(root: root.appendingPathComponent("deletions")),
            inbox: PhoneMacAudioInbox(root: root.appendingPathComponent("received")))
    }
    private func makeContainer() throws -> ModelContainer {
        try ModelContainer(for: Recording.self, AudioAsset.self, Transcript.self, TranscriptSegment.self,
            Speaker.self, MeetingAnalysis.self, AnalysisItem.self, ProcessingJob.self, ProcessingResult.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
    }
    private func makeFixture() throws -> (root: URL, source: URL, envelope: CloudRecordingEnvelope) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("incoming-mac-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let source = root.appendingPathComponent("source.m4a")
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 22_050)!
        buffer.frameLength = 22_050
        for index in 0..<22_050 { buffer.floatChannelData![0][index] = Float(sin(Double(index) * 2 * .pi * 440 / 44_100) * 0.2) }
        do {
            let file = try AVAudioFile(forWriting: source, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 96_000])
            try file.write(from: buffer)
        }
        let duration = try AVAudioPlayer(contentsOf: source).duration
        let checksum = try #require(RecordingFileManager.checksum(of: source))
        let size = Int64(try source.resourceValues(forKeys: [.fileSizeKey]).fileSize!)
        let recording = Recording(title: "Capturada no Mac", createdAt: Date(timeIntervalSince1970: 100), duration: duration,
            originalAudioPath: source.path, captureSessionID: UUID())
        let audio = CloudAudioDescriptor(format: "m4a", totalBytes: size, duration: duration, checksum: checksum,
            artifacts: [.init(remoteName: "audio.m4a", checksum: checksum, byteCount: size)])
        var envelope = CloudRecordingEnvelope(recording: recording, audio: audio)
        envelope.originDevice = "mac"
        return (root, source, envelope)
    }
}
