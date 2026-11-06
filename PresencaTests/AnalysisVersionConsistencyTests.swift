import Foundation
import SwiftData
import Testing
@testable import Prometheus

/// Inferência controlada, sem Apple Intelligence ou rede. A conclusão só
/// acontece depois de o teste alterar/cancelar a versão de origem.
private actor PendingIntelligence: IntelligenceProvider {
    private var pending: CheckedContinuation<MeetingAnalysisDraft, Error>?
    private var started: CheckedContinuation<Void, Never>?
    func analyze(transcript: TranscriptDraft, profile: ProcessingProfile) async throws -> MeetingAnalysisDraft {
        try await withCheckedThrowingContinuation {
            pending = $0
            started?.resume()
            started = nil
        }
    }
    func waitUntilStarted() async {
        if pending != nil { return }
        await withCheckedContinuation { started = $0 }
    }
    func finish() {
        pending?.resume(returning: .init(summary: "Resumo novo", items: [
            .init(kind: .actionItem, text: "Revisar proposta", sourceTimestamp: 1)
        ]))
        pending = nil
    }
}

@MainActor
struct AnalysisVersionConsistencyTests {
    private func context() throws -> ModelContext {
        let container = try ModelContainer(for: Recording.self, AudioAsset.self, Transcript.self,
            TranscriptSegment.self, Speaker.self, MeetingAnalysis.self, AnalysisItem.self,
            ProcessingJob.self, ProcessingResult.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        return ModelContext(container)
    }

    private func fixture(in context: ModelContext) throws -> Recording {
        let recording = Recording(title: "Sintética", createdAt: Date(timeIntervalSince1970: 100),
            duration: 12, originalAudioPath: "OriginalAudio/synthetic.m4a")
        recording.notes = "Nota manual preservada"
        let transcript = Transcript(languageIdentifier: "pt-BR", engine: "Fixture", engineVersion: "1",
            text: "Vamos revisar a proposta amanhã.")
        transcript.createdAt = Date(timeIntervalSince1970: 100)
        let segment = TranscriptSegment(startTime: 1, endTime: 11, text: transcript.text)
        segment.transcript = transcript
        transcript.segments.append(segment)
        transcript.recording = recording
        recording.transcripts.append(transcript)
        let job = ProcessingJob(recording: recording, profile: .balanced, shouldPreferMac: false)
        job.stateRaw = JobState.completed.rawValue
        let result = ProcessingResult(kind: .initial, transcript: transcript.text, summary: "Resumo anterior")
        result.sourceTranscriptID = transcript.id
        result.job = job
        job.results.append(result)
        recording.processingJobs.append(job)
        recording.activeResultID = result.id
        context.insert(recording)
        try context.save()
        return recording
    }

    private func audio() -> CloudAudioDescriptor {
        .init(format: "m4a", totalBytes: 100, duration: 12, checksum: "fixture", artifacts: [])
    }

    private func analysis(_ summary: String, source: UUID?, date: TimeInterval,
                          recording: Recording, context: ModelContext) -> MeetingAnalysis {
        let result = MeetingAnalysis(summary: summary, sourceTranscriptID: source)
        result.createdAt = Date(timeIntervalSince1970: date)
        result.recording = recording
        recording.analyses.append(result)
        context.insert(result)
        return result
    }

    @Test func envelopeNeverPairsCurrentTextWithStaleOrUnboundSummary() throws {
        let context = try context()
        let recording = try fixture(in: context)
        let current = recording.transcripts[0]
        _ = analysis("Resumo obsoleto", source: UUID(), date: 300, recording: recording, context: context)
        _ = analysis("Legado sem vínculo", source: nil, date: 400, recording: recording, context: context)
        let absent = CloudRecordingEnvelope(recording: recording, audio: audio())
        #expect(absent.analysis == nil && absent.analysisSourceTranscriptID == nil)
        let matching = analysis("Resumo correto", source: current.id, date: 200, recording: recording, context: context)
        let envelope = CloudRecordingEnvelope(recording: recording, audio: audio())
        #expect(envelope.schemaVersion == 3)
        #expect(envelope.analysis?.id == matching.id)
        #expect(envelope.analysisSourceTranscriptID == envelope.transcript?.id)
        let data = try JSONEncoder.prometheusCloudEncoder.encode(envelope)
        let decoded = try JSONDecoder.prometheusCloudDecoder.decode(CloudRecordingEnvelope.self, from: data)
        #expect(decoded == envelope)
        let exported = MeetingExportSnapshot.make(from: recording)
        #expect(exported.summary == "Resumo correto" && exported.transcript == current.text)
        // Invalidar o resumo não remove o registro local nem envia tarefas sem evidência.
        let item = AnalysisItem(kind: .actionItem, text: "Tarefa sem evidência", sourceTimestamp: 8)
        item.analysis = matching; matching.items.append(item); context.insert(item)
        #expect(CloudRecordingEnvelope(recording: recording, audio: audio()).analysis == nil)
        #expect(MeetingExportSnapshot.make(from: recording).summary == nil)
        #expect(MeetingExportSnapshot.make(from: recording).analysisItems.isEmpty)
        #expect(recording.analyses.count == 3 && matching.items.count == 1)
    }

    @Test func legacyEnvelopeWithoutProvenanceStillDecodes() throws {
        let context = try context()
        let recording = try fixture(in: context)
        let data = try JSONEncoder.prometheusCloudEncoder.encode(CloudRecordingEnvelope(recording: recording, audio: audio()))
        var legacy = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        legacy["schemaVersion"] = 2
        legacy.removeValue(forKey: "analysisSourceTranscriptID")
        let decoded = try JSONDecoder.prometheusCloudDecoder.decode(CloudRecordingEnvelope.self,
            from: JSONSerialization.data(withJSONObject: legacy))
        #expect(decoded.schemaVersion == 2 && decoded.analysisSourceTranscriptID == nil)
        #expect(decoded.transcript?.id == recording.transcripts[0].id)
    }

    @Test(arguments: ["newVersion", "changedText", "changedVoice", "duration", "cancel", "delete"])
    func lateLocalInferenceDoesNotWriteToChangedOrDeletedSource(change: String) async throws {
        let context = try context()
        let recording = try fixture(in: context)
        let source = recording.transcripts[0]
        let activeID = recording.activeResultID
        let provider = PendingIntelligence()
        let coordinator = MeetingAnalysisCoordinator(provider: provider)
        let task = Task { await coordinator.analyze(recording: recording, in: context, profile: .balanced) }
        await provider.waitUntilStarted()
        switch change {
        case "newVersion":
            let newer = Transcript(languageIdentifier: "pt-BR", engine: "Fixture", engineVersion: "2", text: "Outra versão")
            newer.recording = recording; recording.transcripts.append(newer); context.insert(newer)
        case "changedText": source.text = "Texto alterado sem mudar UUID"
        case "changedVoice": source.segments[0].speakerID = UUID()
        case "duration": recording.duration = 20
        case "cancel": task.cancel()
        default: context.delete(recording); try context.save()
        }
        await provider.finish()
        await task.value
        #expect(try context.fetch(FetchDescriptor<MeetingAnalysis>()).isEmpty)
        if change != "delete" {
            #expect(recording.activeResultID == activeID)
            #expect(recording.processingJobs.flatMap(\.results)[0].summary == "Resumo anterior")
            #expect(recording.notes == "Nota manual preservada")
        }
        guard case .failed = coordinator.state else { Issue.record("Conclusão obsoleta aceita"); return }
    }

    @Test(arguments: [true, false])
    func localAnalysisUpdatesOnlyResultFromSameSource(matchingActiveResult: Bool) async throws {
        let context = try context()
        let recording = try fixture(in: context)
        let result = recording.processingJobs.flatMap(\.results)[0]
        if !matchingActiveResult { result.sourceTranscriptID = UUID() }
        let provider = PendingIntelligence()
        let coordinator = MeetingAnalysisCoordinator(provider: provider)
        let task = Task { await coordinator.analyze(recording: recording, in: context, profile: .balanced) }
        await provider.waitUntilStarted()
        await provider.finish()
        await task.value
        #expect(coordinator.state == .completed)
        #expect(recording.analyses.count == 1)
        #expect(recording.analyses[0].sourceTranscriptID == recording.transcripts[0].id)
        #expect(result.summary == (matchingActiveResult ? "Resumo novo" : "Resumo anterior"))
        #expect(recording.notes == "Nota manual preservada")
    }

    private func refinement(for recording: Recording, schema: Int = 1, recordingID: UUID? = nil,
                            profile: String = "quality", summary: String = "Resumo do Mac",
                            items: [CloudAnalysisItem] = [], engine: String = "Fixture Mac",
                            date: TimeInterval = 1_000, analysisID: UUID = UUID()) -> CloudMacRefinement {
        .init(schemaVersion: schema, id: UUID(), recordingID: recordingID ?? recording.id,
            sourceTranscriptID: recording.transcripts[0].id, createdAt: Date(timeIntervalSince1970: date),
            profileRaw: profile, analysis: .init(id: analysisID, summary: summary, items: items), engineVersion: engine)
    }

    @Test(arguments: ["schema", "otherRecording", "profile", "summary", "engine", "unanchored", "noAnchor", "duplicate", "kind", "nan"])
    func invalidMacRefinementCannotMutateLibrary(failure: String) throws {
        let context = try context()
        let recording = try fixture(in: context)
        let originalID = recording.activeResultID
        let item = CloudAnalysisItem(id: UUID(), kind: "actionItem", text: "Revisar", sourceTimestamp: 1, assignee: nil, dueDate: nil)
        let invalid = refinement(for: recording, schema: failure == "schema" ? 2 : 1,
            recordingID: failure == "otherRecording" ? UUID() : recording.id,
            profile: failure == "profile" ? "inventado" : "quality", summary: failure == "summary" ? "  " : "Resumo",
            items: ["unanchored", "noAnchor", "kind", "nan"].contains(failure) ? [
                .init(id: UUID(), kind: failure == "kind" ? "inventado" : "actionItem", text: "Revisar",
                    sourceTimestamp: failure == "noAnchor" ? nil : (failure == "nan" ? .nan : 9), assignee: nil, dueDate: nil)
            ] : (failure == "duplicate" ? [item, item] : []), engine: failure == "engine" ? " " : "Fixture")
        #expect(try !CloudRecordingSyncCoordinator(transport: OfflinePhoneCloudTransport()).acceptMacRefinement(invalid, recording: recording, in: context))
        #expect(recording.analyses.isEmpty && recording.processingJobs.count == 1)
        #expect(recording.activeResultID == originalID)
        #expect(recording.notes == "Nota manual preservada")
    }

    @Test func validMacRefinementPersistsIdempotentlyAndDoesNotReplaceNewerAnalysis() throws {
        let context = try context()
        let recording = try fixture(in: context)
        let sync = CloudRecordingSyncCoordinator(transport: OfflinePhoneCloudTransport())
        let item = CloudAnalysisItem(id: UUID(), kind: "actionItem", text: "Revisar", sourceTimestamp: 1, assignee: nil, dueDate: nil)
        let incoming = refinement(for: recording, items: [item])
        #expect(try sync.acceptMacRefinement(incoming, recording: recording, in: context))
        let resultID = recording.activeResultID
        #expect(try !sync.acceptMacRefinement(incoming, recording: recording, in: context))
        #expect(recording.analyses.count == 1 && recording.processingJobs.count == 2)
        #expect(recording.analyses[0].createdAt == incoming.createdAt)
        let reopened = ModelContext(context.container)
        let persisted = try #require(reopened.fetch(FetchDescriptor<Recording>()).first)
        #expect(persisted.analyses[0].sourceTranscriptID == recording.transcripts[0].id)
        #expect(persisted.activeResultID == resultID)
        #expect(persisted.analyses[0].items.first?.id == item.id)
        _ = analysis("Análise local mais recente", source: recording.transcripts[0].id, date: 2_000, recording: recording, context: context)
        #expect(try !sync.acceptMacRefinement(refinement(for: recording, date: 1_500), recording: recording, in: context))
        #expect(recording.activeResultID == resultID && recording.analyses.count == 2)
    }

    @Test(arguments: [true, false])
    func remoteUniqueIDsCannotOverwriteAnotherRecording(collideAnalysis: Bool) throws {
        let context = try context()
        let recording = try fixture(in: context)
        let other = try fixture(in: context)
        let existing = analysis("Outra reunião", source: other.transcripts[0].id, date: 200, recording: other, context: context)
        let existingItem = AnalysisItem(kind: .keyPoint, text: "Item manual")
        existingItem.analysis = existing; existing.items.append(existingItem); context.insert(existingItem)
        try context.save()
        let invalid = refinement(for: recording, items: [
            .init(id: collideAnalysis ? UUID() : existingItem.id, kind: "keyPoint", text: "Remoto", sourceTimestamp: nil, assignee: nil, dueDate: nil)
        ], analysisID: collideAnalysis ? existing.id : UUID())
        #expect(try !CloudRecordingSyncCoordinator(transport: OfflinePhoneCloudTransport()).acceptMacRefinement(invalid, recording: recording, in: context))
        #expect(recording.analyses.isEmpty)
        #expect(other.analyses[0].summary == "Outra reunião" && existingItem.text == "Item manual")
    }
}
