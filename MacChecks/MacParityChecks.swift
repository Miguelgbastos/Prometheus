import Foundation

@MainActor final class FixtureOrganizerWriter: MacOrganizerWriting {
    var writes = 0
    var requests = 0
    var grant = true
    var fail = false
    var revoke = false
    var received: [MacOrganizerDraft] = []
    func requestAccess(_ kind: MacOrganizerKind) async throws -> Bool { requests += 1; return grant }
    func lists() -> [MacReminderList] { [.init(id: "list", title: "Lista sintética")] }
    func write(_ drafts: [MacOrganizerDraft], kind: MacOrganizerKind, listID: String?) throws -> [String] {
        writes += 1
        if revoke { throw MacOrganizerError.permissionOrList }
        if fail { throw CocoaError(.fileWriteUnknown) }
        received = drafts
        return drafts.map { "fixture-\($0.id)" }
    }
}

actor FixtureOrganizerCoordination: MeetingOrganizerCloudCoordinating {
    private var held = Set<String>()
    private var outcomes: [MeetingOrganizerCreationOutcome] = []
    private var failReserve = false
    private var failFinish = false
    private let afterReserve: (@Sendable () async -> Void)?

    init(afterReserve: (@Sendable () async -> Void)? = nil) { self.afterReserve = afterReserve }

    func reserve(recordingID: UUID, keys: [String]) async throws -> MeetingOrganizerCreationClaim {
        guard !failReserve else { throw MeetingOrganizerCreationError.unavailable }
        guard held.isDisjoint(with: keys) else { throw MeetingOrganizerCreationError.alreadyHandled }
        held.formUnion(keys)
        if let afterReserve { await afterReserve() }
        return .init(recordingID: recordingID, token: UUID(), keys: keys)
    }

    func finish(_ claim: MeetingOrganizerCreationClaim, outcome: MeetingOrganizerCreationOutcome) async throws {
        guard !failFinish else { throw MeetingOrganizerCreationError.unavailable }
        outcomes.append(outcome)
        if outcome == .cancelled { held.subtract(claim.keys) }
    }

    func setFailure(reserve: Bool = false, finish: Bool = false) { failReserve = reserve; failFinish = finish }
    func recordedOutcomes() -> [MeetingOrganizerCreationOutcome] { outcomes }
}

@MainActor final class FixtureOrganizerSource { var current = true }
@MainActor final class FixtureOrganizerSyncConsent { var enabled = true }

@main struct MacParityChecks {
    @MainActor static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("prometheus-parity-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let text = CloudTranscript(id: UUID(), languageIdentifier: "pt-BR", engine: "Fixture", engineVersion: "1",
            text: "Enviar proposta. Reunir amanhã.", segments: [.init(id: UUID(), startTime: 1, endTime: 10,
                text: "Enviar proposta. Reunir amanhã.", speakerID: nil, confidence: nil)])
        let action = CloudAnalysisItem(id: UUID(), kind: "actionItem", text: "Enviar proposta", sourceTimestamp: 1, assignee: nil, dueDate: nil)
        let decision = CloudAnalysisItem(id: UUID(), kind: "decision", text: "Revisar proposta", sourceTimestamp: 1, assignee: nil, dueDate: nil)
        let analysis = CloudMeetingAnalysis(id: UUID(), summary: "Proposta", items: [action, decision])
        var envelope = CloudRecordingEnvelope(schemaVersion: 3, recordingID: UUID(), title: "Original", createdAt: .now,
            startedAt: nil, endedAt: nil, duration: 12, state: "saved", notes: "Nota original", languageIdentifier: "pt-BR",
            captureSessionID: nil, audio: .init(format: "m4a", totalBytes: 4, duration: 12, checksum: nil, artifacts: []),
            transcript: text, speakers: nil, analysis: analysis, analysisSourceTranscriptID: text.id)
        var request = MacOrganizerRequest.make(envelope: envelope, transcript: text, analysis: analysis, kind: .reminders)!
        precondition(request.drafts.count == 1 && request.drafts[0].id == action.id && request.drafts[0].usesSuggestedDate)
        precondition(!request.drafts[0].includeDueDate)
        precondition(MacOrganizerRequest.isReady(request.drafts, kind: .reminders))
        request.drafts[0].includeDueDate = true
        precondition(!MacOrganizerRequest.isReady(request.drafts, kind: .reminders))
        request.drafts[0].scheduleReviewed = true
        precondition(MacOrganizerRequest.isReady(request.drafts, kind: .reminders))
        precondition(MacOrganizerRequest.make(envelope: envelope, transcript: text, analysis: analysis, kind: .events) == nil)
        let unsupported = CloudMeetingAnalysis(id: UUID(), summary: "Resumo", items: [
            .init(id: UUID(), kind: "keyPoint", text: "Informação", sourceTimestamp: nil, assignee: nil, dueDate: nil)])
        precondition(MacOrganizerRequest.make(envelope: envelope, transcript: text, analysis: unsupported, kind: .events) == nil)
        let quote = "Marcamos reunião amanhã às 15h até 16h na sala azul."
        let typedTranscript = CloudTranscript(id: UUID(), languageIdentifier: "pt-BR", engine: "Fixture", engineVersion: "1",
            text: quote, segments: [.init(id: UUID(), startTime: 1, endTime: 10, text: quote, speakerID: nil, confidence: nil)])
        let context = MeetingAnalysisContext(recordedAt: ISO8601DateFormatter().date(from: "2026-10-23T12:00:00Z")!,
            timeZoneIdentifier: "America/Sao_Paulo")
        let typedItem = CloudAnalysisItem(id: UUID(), kind: "decision", text: "Reunião na sala azul", sourceTimestamp: 1,
            assignee: nil, dueDate: nil, organizer: .make(intent: "event", kind: "decision", quote: quote,
                dateText: "amanhã", startTimeText: "às 15h", endTimeText: "16h", location: "sala azul", context: context))
        let typedAnalysis = CloudMeetingAnalysis(id: UUID(), summary: "Reunião marcada.", items: [typedItem])
        let typedRequest = MacOrganizerRequest.make(envelope: envelope, transcript: typedTranscript, analysis: typedAnalysis, kind: .events)!
        precondition(typedRequest.drafts.count == 1 && typedRequest.drafts[0].evidenceQuote == quote)
        precondition(typedRequest.drafts[0].location == "sala azul" && typedRequest.drafts[0].timeZoneIdentifier == "America/Sao_Paulo")
        precondition(!typedRequest.drafts[0].usesSuggestedDate && !typedRequest.drafts[0].usesSuggestedEnd)
        precondition(MacOrganizerRequest.isReady(typedRequest.drafts, kind: .events))
        precondition(MacOrganizerRequest.make(envelope: envelope, transcript: typedTranscript, analysis: typedAnalysis, kind: .reminders) == nil)
        let sharedEventSuggestion = AppleOrganizerSuggestionPolicy.calendarSuggestions(from: [
            .init(id: typedItem.id, kind: .decision, text: typedItem.text, dueDate: typedItem.dueDate,
                organizer: typedItem.organizer, sourceTimestamp: typedItem.sourceTimestamp, assignee: typedItem.assignee)
        ], defaultStartDate: .distantPast).first!
        precondition(typedRequest.key(for: typedRequest.drafts[0]) == AppleOrganizerSuggestionPolicy.receiptKey(
            for: envelope.id, suggestion: sharedEventSuggestion, intent: .event))
        let combinedQuote = "Maria deve enviar a proposta e atualizar o contrato amanhã."
        let combinedTranscript = CloudTranscript(id: UUID(), languageIdentifier: "pt-BR", engine: "Fixture", engineVersion: "1",
            text: combinedQuote, segments: [.init(id: UUID(), startTime: 1, endTime: 10, text: combinedQuote, speakerID: nil, confidence: nil)])
        let combinedMetadata = MeetingOrganizerMetadata.make(intent: "task", kind: "actionItem", quote: combinedQuote,
            dateText: "amanhã", startTimeText: nil, endTimeText: nil, location: nil, context: context)
        let combinedAnalysis = CloudMeetingAnalysis(id: UUID(), summary: "Duas tarefas para Maria.", items: [
            .init(id: UUID(), kind: "actionItem", text: "Enviar a proposta", sourceTimestamp: 1, assignee: "Maria", dueDate: nil, organizer: combinedMetadata),
            .init(id: UUID(), kind: "actionItem", text: "Atualizar o contrato", sourceTimestamp: 1, assignee: "Maria", dueDate: nil, organizer: combinedMetadata)
        ])
        let combinedRequest = MacOrganizerRequest.make(envelope: envelope, transcript: combinedTranscript, analysis: combinedAnalysis, kind: .reminders)!
        precondition(combinedRequest.drafts.count == 2)
        precondition(combinedRequest.key(for: combinedRequest.drafts[0]) != combinedRequest.key(for: combinedRequest.drafts[1]))
        var invalid = request.drafts
        invalid[0].title = "   "
        precondition(!MacOrganizerRequest.isValid(invalid, kind: .reminders))
        invalid = request.drafts; invalid[0].end = invalid[0].start
        precondition(!MacOrganizerRequest.isValid(invalid, kind: .events))
        invalid[0].start = Date(timeIntervalSince1970: .nan)
        precondition(!MacOrganizerRequest.isValid(invalid, kind: .reminders))
        invalid = request.drafts; invalid[0].timeZoneIdentifier = "Unknown/Invalid"
        precondition(!MacOrganizerRequest.isValid(invalid, kind: .reminders))
        invalid = request.drafts; invalid[0].location = String(repeating: "x", count: 1_001)
        precondition(!MacOrganizerRequest.isValid(invalid, kind: .events))
        invalid = request.drafts; invalid[0].sourceTimestamp = .nan
        precondition(invalid[0].evidenceTimeLabel == nil)
        invalid[0].sourceTimestamp = 3_661
        precondition(invalid[0].evidenceTimeLabel == "1:01:01")
        let writer = FixtureOrganizerWriter()
        let receiptRoot = root.appendingPathComponent("receipts")
        let service = MacOrganizerService(writer: writer, root: receiptRoot)
        let otherWindow = MacOrganizerService(writer: writer, root: receiptRoot)
        precondition(writer.requests == 0 && writer.writes == 0)
        do { _ = try service.create(request, listID: "list", sourceIsCurrent: { false }); preconditionFailure() }
        catch MacOrganizerError.staleSource {}
        precondition(writer.writes == 0)
        var unreviewed = request
        unreviewed.drafts[0].scheduleReviewed = false
        do { _ = try service.create(unreviewed, listID: "list", sourceIsCurrent: { true }); preconditionFailure() }
        catch MacOrganizerError.invalidDraft {}
        precondition(writer.writes == 0)
        writer.grant = false
        let denied = try await service.requestAccess(.reminders)
        precondition(!denied && writer.writes == 0)
        writer.grant = true
        let allowed = try await service.requestAccess(.reminders)
        precondition(allowed)
        var edited = request
        edited.drafts[0].title = "Título revisado"
        let created = try service.create(edited, listID: "list", sourceIsCurrent: { true })
        precondition(created == 1)
        precondition(writer.received[0].title == "Título revisado")
        for instance in [service, otherWindow, MacOrganizerService(writer: writer, root: receiptRoot)] {
            do { _ = try instance.create(request, listID: "list", sourceIsCurrent: { true }); preconditionFailure() }
            catch MacOrganizerError.alreadyHandled {}
        }
        precondition(writer.writes == 1)
        let regeneratedAnalysis = CloudMeetingAnalysis(id: UUID(), summary: "Outro resumo", items: [
            .init(id: UUID(), kind: "actionItem", text: action.text, sourceTimestamp: action.sourceTimestamp, assignee: nil, dueDate: nil)])
        let regenerated = MacOrganizerRequest.make(envelope: envelope, transcript: text, analysis: regeneratedAnalysis, kind: .reminders)!
        precondition(regenerated.analysisID != request.analysisID && regenerated.drafts[0].id != request.drafts[0].id)
        precondition(regenerated.key(for: regenerated.drafts[0]) == request.key(for: request.drafts[0]))
        do { _ = try service.create(regenerated, listID: "list", sourceIsCurrent: { true }); preconditionFailure() }
        catch MacOrganizerError.alreadyHandled {}
        precondition(writer.writes == 1)
        let failing = MacOrganizerService(writer: writer, root: root.appendingPathComponent("failure"))
        writer.fail = true
        do { _ = try failing.create(request, listID: "list", sourceIsCurrent: { true }); preconditionFailure() } catch {}
        writer.fail = false
        do { _ = try failing.create(request, listID: "list", sourceIsCurrent: { true }); preconditionFailure() }
        catch MacOrganizerError.alreadyHandled {}
        precondition(writer.writes == 2)
        let revoked = MacOrganizerService(writer: writer, root: root.appendingPathComponent("revoked"))
        writer.revoke = true
        do { _ = try revoked.create(request, listID: "list", sourceIsCurrent: { true }); preconditionFailure() }
        catch MacOrganizerError.permissionOrList {}
        precondition(!revoked.wasHandled(request.drafts[0], in: request))
        writer.revoke = false
        let recoveredCount = try revoked.create(request, listID: "list", sourceIsCurrent: { true })
        precondition(recoveredCount == 1 && writer.writes == 4)
        let corruptRoot = root.appendingPathComponent("corrupt")
        try FileManager.default.createDirectory(at: corruptRoot, withIntermediateDirectories: true)
        try Data("invalid".utf8).write(to: corruptRoot.appendingPathComponent("receipts-v1.json"))
        let corrupt = MacOrganizerService(writer: writer, root: corruptRoot)
        precondition(corrupt.error != nil)
        do { _ = try corrupt.create(request, listID: "list", sourceIsCurrent: { true }); preconditionFailure() } catch {}
        precondition(writer.writes == 4)

        let cloudWriter = FixtureOrganizerWriter()
        let coordination = FixtureOrganizerCoordination()
        let firstDevice = MacOrganizerService(writer: cloudWriter, root: root.appendingPathComponent("cloud-first"))
        let secondDevice = MacOrganizerService(writer: cloudWriter, root: root.appendingPathComponent("cloud-second"))
        let cloudCount = try await firstDevice.createWithCoordination(request, listID: "list", coordination: coordination, sourceIsCurrent: { true })
        precondition(cloudCount == 1 && cloudWriter.writes == 1)
        do {
            _ = try await secondDevice.createWithCoordination(regenerated, listID: "list", coordination: coordination, sourceIsCurrent: { true })
            preconditionFailure()
        } catch MeetingOrganizerCreationError.alreadyHandled {}
        precondition(cloudWriter.writes == 1)
        let cloudOutcomes = await coordination.recordedOutcomes()
        precondition(cloudOutcomes == [.created])

        let unavailable = FixtureOrganizerCoordination()
        await unavailable.setFailure(reserve: true)
        let noConnection = MacOrganizerService(writer: cloudWriter, root: root.appendingPathComponent("cloud-offline"))
        do {
            _ = try await noConnection.createWithCoordination(request, listID: "list", coordination: unavailable, sourceIsCurrent: { true })
            preconditionFailure()
        } catch MeetingOrganizerCreationError.unavailable {}
        precondition(cloudWriter.writes == 1)

        let source = FixtureOrganizerSource()
        let changed = FixtureOrganizerCoordination(afterReserve: { await MainActor.run { source.current = false } })
        let changing = MacOrganizerService(writer: cloudWriter, root: root.appendingPathComponent("cloud-stale"))
        do {
            _ = try await changing.createWithCoordination(request, listID: "list", coordination: changed, sourceIsCurrent: { source.current })
            preconditionFailure()
        } catch MacOrganizerError.staleSource {}
        let changedOutcomes = await changed.recordedOutcomes()
        precondition(changedOutcomes == [.cancelled] && cloudWriter.writes == 1)

        let syncConsent = FixtureOrganizerSyncConsent()
        let enabledAtReview = syncConsent.enabled
        let changedConsent = FixtureOrganizerCoordination(afterReserve: { await MainActor.run { syncConsent.enabled = false } })
        let consentService = MacOrganizerService(writer: cloudWriter, root: root.appendingPathComponent("cloud-consent-changed"))
        do {
            _ = try await consentService.createWithCoordination(request, listID: "list", coordination: changedConsent,
                sourceIsCurrent: { syncConsent.enabled == enabledAtReview })
            preconditionFailure()
        } catch MacOrganizerError.staleSource {}
        let consentOutcomes = await changedConsent.recordedOutcomes()
        precondition(consentOutcomes == [.cancelled] && cloudWriter.writes == 1)

        let pendingAck = FixtureOrganizerCoordination()
        await pendingAck.setFailure(finish: true)
        let ackService = MacOrganizerService(writer: cloudWriter, root: root.appendingPathComponent("cloud-pending"))
        let ackCount = try await ackService.createWithCoordination(request, listID: "list", coordination: pendingAck, sourceIsCurrent: { true })
        precondition(ackCount == 1 && ackService.creationNotice != nil && cloudWriter.writes == 2)
        let pendingOther = MacOrganizerService(writer: cloudWriter, root: root.appendingPathComponent("cloud-pending-other"))
        do {
            _ = try await pendingOther.createWithCoordination(request, listID: "list", coordination: pendingAck, sourceIsCurrent: { true })
            preconditionFailure()
        } catch MeetingOrganizerCreationError.alreadyHandled {}
        precondition(cloudWriter.writes == 2)

        let ambiguous = FixtureOrganizerCoordination()
        let ambiguousService = MacOrganizerService(writer: cloudWriter, root: root.appendingPathComponent("cloud-ambiguous"))
        cloudWriter.fail = true
        do {
            _ = try await ambiguousService.createWithCoordination(request, listID: "list", coordination: ambiguous, sourceIsCurrent: { true })
            preconditionFailure()
        } catch {}
        cloudWriter.fail = false
        let ambiguousOutcomes = await ambiguous.recordedOutcomes()
        precondition(ambiguousOutcomes == [.uncertain] && cloudWriter.writes == 3)
        let ambiguousOther = MacOrganizerService(writer: cloudWriter, root: root.appendingPathComponent("cloud-ambiguous-other"))
        do {
            _ = try await ambiguousOther.createWithCoordination(regenerated, listID: "list", coordination: ambiguous, sourceIsCurrent: { true })
            preconditionFailure()
        } catch MeetingOrganizerCreationError.alreadyHandled {}
        precondition(cloudWriter.writes == 3)

        let cacheRoot = root.appendingPathComponent("cache")
        let cache = MacLibraryCache(root: cacheRoot)
        try await cache.replace(envelopes: [envelope], refreshedAt: .now)
        let metadata = MacMeetingMetadata(title: "Nome editado", notes: "Nota editada")
        try await cache.saveMetadata(metadata, recordingID: envelope.id)
        // Refresh remoto não apaga as edições locais nem muda o envelope original.
        try await cache.replace(envelopes: [], refreshedAt: .now)
        let reopened = try await MacLibraryCache(root: cacheRoot).load()
        precondition(reopened.localMetadata?[envelope.id.uuidString] == metadata)
        precondition(envelope.title == "Original" && envelope.notes == "Nota original")
        try await cache.remove(recordingIDs: [envelope.id])
        let deleted = try await cache.load()
        precondition(deleted.localMetadata?[envelope.id.uuidString] == nil)
        let legacy = try JSONDecoder.prometheusCloudDecoder.decode(MacLibrarySnapshot.self,
            from: Data("{\"schemaVersion\":1,\"envelopes\":[],\"refinements\":[]}".utf8))
        precondition(legacy.localMetadata == nil)

        let json = MacMeetingExport.content(envelope: envelope, refinement: nil, format: .json, localVersion: nil)
        let object = try JSONSerialization.jsonObject(with: Data(json.utf8)) as! [String: Any]
        precondition(object["phoneAnalysis"] != nil && object["macWorkRequest"] == nil && object["sourceAudio"] == nil)
        envelope.analysisSourceTranscriptID = UUID()
        let staleJSON = MacMeetingExport.content(envelope: envelope, refinement: nil, format: .json, localVersion: nil)
        let staleObject = try JSONSerialization.jsonObject(with: Data(staleJSON.utf8)) as! [String: Any]
        precondition(staleObject["phoneAnalysis"] == nil)
        let original = root.appendingPathComponent("original.m4a")
        let copy = root.appendingPathComponent("copy.m4a")
        let bytes = Data([0, 1, 2, 3, 4])
        try bytes.write(to: original)
        try MacMeetingExport.copyOriginalAudio(original, to: copy)
        let copied = try Data(contentsOf: copy)
        precondition(copied == bytes)
        do { try MacMeetingExport.copyOriginalAudio(original, to: original); preconditionFailure() } catch {}
        do { try MacMeetingExport.copyOriginalAudio(original, to: copy); preconditionFailure() } catch {}
        let preserved = try Data(contentsOf: original)
        precondition(preserved == bytes)
        print("PASS: sugestões tipadas com evidência/fuso/local, tarefas sem prazo, revisão obrigatória de datas provisórias, duplicações em regeneração/janelas/reabertura, CAS sintético entre aparelhos, indisponibilidade de rede, fonte obsoleta após await, confirmação pendente, reserva ambígua, cache legado/edições/exclusão, JSON e cópia imutável. Sem EventKit real, microfone ou iCloud.")
    }
}
