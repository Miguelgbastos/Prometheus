import Foundation
import SwiftData
import Testing
@testable import Prometheus

@MainActor struct MeetingVersionSelectionTests {
    @Test func preferMacAutomaticallyAdoptsValidResultAndPreservesFallbackAndHistory() throws {
        let context = ModelContext(try container())
        let (recording, version, _) = try fixture(in: context)
        let phoneID = recording.transcripts.first?.id
        let resultIDs = Set(recording.processingJobs.flatMap(\.results).map(\.id))
        let job = ProcessingJob(recording: recording, profile: .balanced, shouldPreferMac: true)
        job.stateRaw = JobState.completed.rawValue
        // O prazo encerrado não cancela a preferência de leitura.
        job.createdAt = .now.addingTimeInterval(-7_200)
        job.fallbackAfter = .now.addingTimeInterval(-5_400)
        recording.processingJobs.append(job)
        try context.save()
        #expect(MeetingVersionSelection.prefersMac(recording))
        #expect(MeetingVersionSelection.choice(in: recording) == nil)
        #expect(MeetingVersionSelection.resolve(recording).macVersion?.id == version.id)
        #expect(MeetingVersionSelection.resolve(recording).analysis == version.analysis)
        #expect(recording.transcripts.first?.id == phoneID)
        #expect(Set(recording.processingJobs.flatMap(\.results).map(\.id)) == resultIDs)
        #expect(MeetingExportSnapshot.make(from: recording).transcriptOrigin == "Mac")
        // Se a origem muda, o Mac antigo não é reapresentado como atual.
        let replacement = Transcript(languageIdentifier: "pt-BR", engine: "Fixture", engineVersion: "2", text: "Novo texto da origem")
        replacement.createdAt = .distantFuture
        replacement.recording = recording
        recording.transcripts.append(replacement)
        try context.save()
        let fallback = MeetingVersionSelection.resolve(recording)
        #expect(!fallback.isMac && !fallback.needsReview)
        #expect(fallback.transcript?.id == replacement.id)
        #expect(Set(recording.processingJobs.flatMap(\.results).map(\.id)) == resultIDs)
    }
    private func container(url: URL? = nil) throws -> ModelContainer {
        let schema = Schema([Recording.self, AudioAsset.self, Transcript.self, TranscriptSegment.self,
            Speaker.self, MeetingAnalysis.self, AnalysisItem.self, ProcessingJob.self, ProcessingResult.self])
        let configuration = url.map { ModelConfiguration(url: $0, cloudKitDatabase: .none) }
            ?? ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        return try ModelContainer(for: schema, configurations: configuration)
    }

    private func fixture(in context: ModelContext, phone: Bool = true, voices: Bool = true,
                         analysis: Bool = true, duration: TimeInterval = 12) throws -> (Recording, CloudMacTranscription, CloudAudioDescriptor) {
        let recording = Recording(title: "Reunião sintética", createdAt: Date(timeIntervalSince1970: 100), duration: duration,
            originalAudioPath: "OriginalAudio/synthetic.m4a", captureSessionID: UUID())
        recording.notes = "Nota manual preservada"
        recording.audioAsset = AudioAsset(relativeFilePath: recording.originalAudioPath, fileSize: 100, duration: duration, checksum: "fixture")
        recording.audioAsset?.recording = recording
        if phone {
            let speaker = Speaker(displayName: "Nome do iPhone", localLabel: "Falante 1", manuallyAdjusted: true)
            speaker.recording = recording; recording.speakers.append(speaker)
            let transcript = Transcript(languageIdentifier: "pt-BR", engine: "Fixture iPhone", engineVersion: "1", text: "Assunto exclusivo da origem")
            transcript.createdAt = Date(timeIntervalSince1970: 101)
            transcript.recording = recording; recording.transcripts.append(transcript)
            let segment = TranscriptSegment(startTime: 1, endTime: 5, text: transcript.text, speakerID: speaker.id)
            segment.transcript = transcript; transcript.segments.append(segment)
            let annotation = MeetingAnalysis(summary: "Resumo da origem", sourceTranscriptID: transcript.id)
            annotation.recording = recording; recording.analyses.append(annotation)
            let item = AnalysisItem(kind: .actionItem, text: "Tarefa da origem", sourceTimestamp: 1)
            item.analysis = annotation; annotation.items.append(item)
            let job = ProcessingJob(recording: recording, profile: .balanced, shouldPreferMac: false)
            job.stateRaw = JobState.completed.rawValue
            let result = ProcessingResult(kind: .initial, transcript: transcript.text, summary: annotation.summary)
            result.sourceTranscriptID = transcript.id; result.job = job; job.results.append(result)
            recording.processingJobs.append(job); recording.activeResultID = result.id
        }
        context.insert(recording); try context.save()
        let audio = CloudAudioDescriptor(format: "m4a", totalBytes: 100, duration: duration, checksum: "fixture",
            artifacts: [.init(remoteName: "audio.m4a", checksum: "fixture", byteCount: 100)])
        let voice = CloudSpeaker(id: UUID(), displayName: "Nome do Mac", localLabel: "Voz 1", manuallyAdjusted: true)
        let transcript = CloudTranscript(id: UUID(), languageIdentifier: "pt-BR", engine: "Fixture Mac", engineVersion: "1",
            text: "Conteúdo exclusivo revisado no computador. Encerramento.", segments: [
                .init(id: UUID(), startTime: 2, endTime: 5, text: "Conteúdo exclusivo revisado no computador.",
                    speakerID: voices ? voice.id : nil, confidence: 0.8),
                .init(id: UUID(), startTime: 6, endTime: 10, text: "Encerramento.", speakerID: voices ? voice.id : nil, confidence: 0.8)
            ])
        let annotation = CloudMeetingAnalysis(id: UUID(), summary: "Resumo revisado no computador", items: [
            .init(id: UUID(), kind: "actionItem", text: "Tarefa revisada no computador", sourceTimestamp: 2, assignee: nil, dueDate: nil)
        ])
        let version = CloudMacTranscription(schemaVersion: voices ? 3 : 2, recordingID: recording.id,
            sourceTranscriptID: recording.transcripts.first?.id, sourceAudio: audio,
            createdAt: Date(timeIntervalSince1970: 200), transcript: transcript,
            analysis: analysis ? annotation : nil, speakers: voices ? [voice] : nil)
        #expect(try CloudRecordingSyncCoordinator(transport: OfflinePhoneCloudTransport()).acceptMacTranscription(version, recording: recording, audio: audio, in: context))
        return (recording, version, audio)
    }

    private func select(_ version: CloudMacTranscription, recording: Recording, context: ModelContext) throws {
        let target = try #require(MeetingVersionSelection.target(resultID: version.id, in: recording))
        try MeetingVersionSelection.choose(target, recording: recording, in: context)
    }

    @Test func explicitChoiceDrivesReadingSearchExportAndSuggestionsWithoutChangingOriginalsOrCloud() throws {
        let context = ModelContext(try container())
        let (recording, version, audio) = try fixture(in: context)
        let active = recording.activeResultID
        let phoneID = recording.transcripts[0].id
        let speakerID = recording.speakers[0].id
        let envelope = CloudRecordingEnvelope(recording: recording, audio: audio)
        #expect(!MeetingVersionSelection.resolve(recording).isMac)
        try select(version, recording: recording, context: context)
        let reading = MeetingVersionSelection.resolve(recording)
        #expect(reading.isMac && !reading.needsReview && reading.transcript == version.transcript)
        #expect(reading.speakers == version.speakers)
        #expect(reading.analysis == version.analysis)
        let search = reading.searchSnapshot(title: recording.title, notes: recording.notes)
        #expect(MeetingSearchPolicy.firstMatch(in: search, query: "origem") == nil)
        #expect(MeetingSearchPolicy.firstMatch(in: search, query: "exclusivo")?.sourceTimestamp == 2)
        #expect(reading.organizerSources.map(\.text) == ["Tarefa revisada no computador"])
        let suggestions = AppleOrganizerSuggestionPolicy.reminderSuggestions(from: reading.organizerSources, defaultDate: .now)
        #expect(suggestions.map(\.title) == ["Tarefa revisada no computador"])
        let snapshot = MeetingExportSnapshot.make(from: recording)
        #expect(snapshot.transcriptOrigin == "Mac" && snapshot.transcriptID == version.id)
        #expect(snapshot.transcript == version.transcript.text && snapshot.summary == version.analysis?.summary)
        #expect(snapshot.transcriptSegments.first?.speaker == "Nome do Mac")
        #expect(MeetingExportBuilder.markdown(for: snapshot).contains("Versão principal neste iPhone: Mac"))
        #expect(!MeetingExportBuilder.plainText(for: snapshot).contains("origem"))
        #expect(recording.transcripts.map(\.id) == [phoneID] && recording.speakers.map(\.id) == [speakerID])
        #expect(recording.speakers[0].displayName == "Nome do iPhone" && recording.analyses.count == 1)
        #expect(recording.activeResultID == active && recording.notes == "Nota manual preservada")
        #expect(CloudRecordingEnvelope(recording: recording, audio: audio) == envelope)
        let choiceID = MeetingVersionSelection.choice(in: recording)?.id
        try select(version, recording: recording, context: context)
        #expect(MeetingVersionSelection.choice(in: recording)?.id == choiceID)
    }

    @Test func returningToPhoneRestoresExactTextNamesSummaryAndExport() throws {
        let context = ModelContext(try container())
        let (recording, version, _) = try fixture(in: context)
        let baseline = MeetingExportSnapshot.make(from: recording)
        try select(version, recording: recording, context: context)
        let choice = try #require(MeetingVersionSelection.choice(in: recording))
        try MeetingVersionSelection.restorePhone(expectedChoiceID: choice.id, recording: recording, in: context)
        #expect(recording.preferredTranscriptChoiceData == nil)
        #expect(!MeetingVersionSelection.resolve(recording).isMac && !MeetingVersionSelection.resolve(recording).needsReview)
        let snapshot = MeetingExportSnapshot.make(from: recording)
        #expect(snapshot.transcriptOrigin == "iPhone" && snapshot.transcript == baseline.transcript)
        #expect(snapshot.summary == baseline.summary && snapshot.transcriptSegments.first?.speaker == "Nome do iPhone")
        #expect(recording.processingJobs.flatMap(\.results).contains { $0.id == version.id })
    }

    @Test(arguments: ["source", "duration", "checksum", "capture", "asset", "size", "payload", "removed", "future", "corrupt", "foreign"])
    func changedOrInvalidSelectionFallsBackWithoutDiscardingHistory(change: String) throws {
        let context = ModelContext(try container())
        let (recording, version, _) = try fixture(in: context)
        try select(version, recording: recording, context: context)
        let data = try #require(recording.preferredTranscriptChoiceData)
        switch change {
        case "source": recording.transcripts[0].id = UUID()
        case "duration": recording.duration = 20
        case "checksum": recording.audioAsset?.checksum = "changed"
        case "capture": recording.captureSessionID = UUID()
        case "asset": recording.audioAsset?.id = UUID()
        case "size": recording.audioAsset?.fileSize = 101
        case "payload": recording.processingJobs.flatMap(\.results).first { $0.id == version.id }?.macTranscriptionData = Data("invalid".utf8)
        case "removed": recording.processingJobs.removeAll { $0.results.contains { $0.id == version.id } }
        case "corrupt": recording.preferredTranscriptChoiceData = Data("invalid".utf8)
        default:
            var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            if change == "future" { object["schemaVersion"] = 99 }
            else { object["recordingID"] = UUID().uuidString }
            recording.preferredTranscriptChoiceData = try JSONSerialization.data(withJSONObject: object)
        }
        let reading = MeetingVersionSelection.resolve(recording)
        #expect(!reading.isMac && reading.needsReview)
        #expect(reading.transcript?.text == "Assunto exclusivo da origem")
        #expect(recording.preferredTranscriptChoiceData != nil)
        #expect(recording.speakers[0].displayName == "Nome do iPhone" && recording.analyses.count == 1)
    }

    @Test(arguments: [true, false])
    func missingMacSummaryOrVoicesNeverBorrowPhoneEvidence(noSummary: Bool) throws {
        let context = ModelContext(try container())
        let (recording, version, _) = try fixture(in: context, voices: noSummary, analysis: !noSummary)
        try select(version, recording: recording, context: context)
        let reading = MeetingVersionSelection.resolve(recording)
        let snapshot = MeetingExportSnapshot.make(from: recording)
        #expect(reading.isMac)
        if noSummary {
            #expect(reading.analysis == nil && reading.organizerSources.isEmpty && snapshot.summary == nil)
        } else {
            #expect(reading.speakers.isEmpty && snapshot.transcriptSegments.allSatisfy { $0.speaker == nil })
        }
        #expect(recording.speakers.count == 1 && recording.analyses.count == 1)
    }

    @Test func confirmationCapturesExactRevisionAndRejectsChangedAudioBeforeSaving() throws {
        let context = ModelContext(try container())
        let (recording, version, audio) = try fixture(in: context)
        let captured = try #require(MeetingVersionSelection.target(resultID: version.id, in: recording))
        var updated = version
        updated.analysis = .init(id: UUID(), summary: "Resumo novo da mesma versão", items: [])
        #expect(try CloudRecordingSyncCoordinator(transport: OfflinePhoneCloudTransport()).acceptMacTranscription(updated, recording: recording, audio: audio, in: context))
        #expect(throws: MeetingVersionSelectionError.self) { try MeetingVersionSelection.choose(captured, recording: recording, in: context) }
        #expect(recording.preferredTranscriptChoiceData == nil)
        let target = try #require(MeetingVersionSelection.target(resultID: version.id, in: recording))
        recording.audioAsset?.id = UUID()
        #expect(throws: MeetingVersionSelectionError.self) { try MeetingVersionSelection.choose(target, recording: recording, in: context) }
        #expect(recording.preferredTranscriptChoiceData == nil)
    }

    @Test func oldRestoreConfirmationCannotClearNewChoice() throws {
        let context = ModelContext(try container())
        let (recording, version, _) = try fixture(in: context)
        try select(version, recording: recording, context: context)
        let old = try #require(MeetingVersionSelection.choice(in: recording))
        try MeetingVersionSelection.restorePhone(expectedChoiceID: old.id, recording: recording, in: context)
        try select(version, recording: recording, context: context)
        #expect(throws: MeetingVersionSelectionError.self) {
            try MeetingVersionSelection.restorePhone(expectedChoiceID: old.id, recording: recording, in: context)
        }
        #expect(MeetingVersionSelection.resolve(recording).isMac)
    }

    @Test func processingRecordingCannotChangeChoice() throws {
        let context = ModelContext(try container())
        let (recording, version, _) = try fixture(in: context)
        let target = try #require(MeetingVersionSelection.target(resultID: version.id, in: recording))
        recording.processingJobs[0].stateRaw = JobState.processing.rawValue
        #expect(throws: MeetingVersionSelectionError.self) { try MeetingVersionSelection.choose(target, recording: recording, in: context) }
        #expect(recording.preferredTranscriptChoiceData == nil)
    }

    @Test func choiceSurvivesDiskReopenAndOriginalBytesRemainUnchanged() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("version-choice-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let audioURL = root.appendingPathComponent("original.m4a")
        let bytes = Data(repeating: 0x2a, count: 100)
        try bytes.write(to: audioURL)
        let url = root.appendingPathComponent("library.store")
        let selectedID: UUID
        do {
            let context = ModelContext(try container(url: url))
            let (recording, version, _) = try fixture(in: context)
            recording.originalAudioPath = audioURL.path
            selectedID = version.id
            try select(version, recording: recording, context: context)
        }
        let reopened = ModelContext(try container(url: url))
        let recording = try #require(reopened.fetch(FetchDescriptor<Recording>()).first)
        #expect(MeetingVersionSelection.resolve(recording).macVersion?.id == selectedID)
        #expect(recording.transcripts.count == 1 && recording.speakers[0].displayName == "Nome do iPhone")
        #expect(try Data(contentsOf: audioURL) == bytes)
        try MeetingVersionSelection.restorePhone(expectedChoiceID: MeetingVersionSelection.choice(in: recording)?.id,
            recording: recording, in: reopened)
        #expect(try Data(contentsOf: audioURL) == bytes)
    }

    @Test func selectedMacWithoutPhoneTranscriptDoesNotRestartAutomaticProcessing() async throws {
        let context = ModelContext(try container())
        let (recording, version, _) = try fixture(in: context, phone: false)
        let failed = ProcessingJob(recording: recording, profile: .balanced, shouldPreferMac: false)
        failed.stateRaw = JobState.failed.rawValue; failed.lastErrorRetryable = true
        recording.processingJobs.append(failed); context.insert(failed); try context.save()
        try select(version, recording: recording, context: context)
        let coordinator = ProcessingCoordinator()
        await coordinator.processQueuedLocalWorkIfNeeded(for: recording, in: context,
            policy: .init(schedule: .manual, deferBelowTwentyPercent: false), resources: .init(batteryLevel: 1,
                isOnExternalPower: true, isOnWiFi: true, lowPowerModeEnabled: false, thermalState: .nominal), locale: nil)
        #expect(coordinator.transcriptionState == .idle && failed.state == .failed)
        #expect(recording.transcripts.isEmpty && recording.activeResultID == nil)
        #expect(MeetingVersionSelection.resolve(recording).macVersion?.id == version.id)
    }

    @Test func incompletePhoneCleanupDoesNotEraseMacAlternativeOrItsSource() throws {
        let context = ModelContext(try container())
        let (recording, version, _) = try fixture(in: context, duration: 600)
        let jobs = recording.processingJobs.map(\.id)
        let sourceID = recording.transcripts[0].id
        let coordinator = ProcessingCoordinator()
        #expect(!coordinator.discardIncompleteDerivedData(for: recording, in: context))
        try select(version, recording: recording, context: context)
        #expect(!coordinator.discardIncompleteDerivedData(for: recording, in: context))
        #expect(MeetingVersionSelection.resolve(recording).isMac)
        #expect(recording.processingJobs.count == jobs.count)
        #expect(Set(recording.processingJobs.map(\.id)) == Set(jobs))
        #expect(recording.transcripts[0].id == sourceID)
    }

    @Test func invalidLegacyAnalysisCanBeRepairedWithoutChangingChosenTranscript() throws {
        let context = ModelContext(try container())
        let (recording, version, audio) = try fixture(in: context)
        try select(version, recording: recording, context: context)
        let choiceID = MeetingVersionSelection.choice(in: recording)?.id
        let result = try #require(recording.processingJobs.flatMap(\.results).first { $0.id == version.id })
        var broken = version
        broken.analysis = .init(id: UUID(), summary: " ", items: [])
        result.macTranscriptionData = try JSONEncoder.prometheusCloudEncoder.encode(broken)
        #expect(!MeetingVersionSelection.resolve(recording).isMac)
        var repaired = version
        repaired.analysis = .init(id: UUID(), summary: "Resumo corrigido da mesma transcrição", items: [])
        #expect(try CloudRecordingSyncCoordinator(transport: OfflinePhoneCloudTransport()).acceptMacTranscription(repaired, recording: recording, audio: audio, in: context))
        #expect(MeetingVersionSelection.resolve(recording).analysis?.summary == repaired.analysis?.summary)
        #expect(MeetingVersionSelection.choice(in: recording)?.id == choiceID)
        #expect(recording.transcripts.count == 1 && recording.speakers[0].displayName == "Nome do iPhone")
    }
}
