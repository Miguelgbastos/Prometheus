import Foundation
import Testing
@testable import Prometheus

struct MeetingAnalysisPromptTests {
    @Test(arguments: ["", "[]", "{}", "null", "\"\"", "```\n[]\n```", "   ", "[1]", "[null]", "{\"summary\":\"texto\"}", "\"resumo\"", "123", "true", "```json\n{\"summary\":\"texto\"}\n```"])
    func placeholderSummaryIsRejected(_ value: String) {
        #expect(!MeetingSummaryQualityPolicy.isUsable(value))
    }
    @Test func meaningfulSummaryIsAccepted() {
        #expect(MeetingSummaryQualityPolicy.isUsable("Foram discutidos os requisitos do projeto."))
    }

    @Test(arguments: [
        "Ana, não envie o contrato amanhã.",
        "Ficou combinado que Ana não precisa enviar o contrato.",
        "João, não agende a reunião de sexta.",
        "Maria não fará a revisão; ela está dispensada dessa tarefa.",
        "Pedro, não mande a proposta ao cliente.",
        "A reunião não foi cancelada. Ana, não envie o contrato amanhã."
    ]) func namedProhibitionsAreNotFutureSuggestions(_ quote: String) {
        let evidence = "[10.000 s] \(quote)"
        #expect(!MeetingAnalysisPrompt.permitsFutureSuggestion(quote))
        #expect(!MeetingAnalysisPrompt.acceptsItem(kind: "actionItem", text: "Executar a ação", quote: quote,
            timestamp: 10, evidence: evidence))
        #expect(MeetingAnalysisPrompt.acceptsItem(kind: "decision", text: "A ação foi dispensada", quote: quote,
            timestamp: 10, evidence: evidence))
    }

    @Test func namingAPersonOrGivingAPositiveReminderDoesNotCreateANegativeDirective() {
        #expect(MeetingAnalysisPrompt.permitsFutureSuggestion("Ana, envie o contrato amanhã."))
        #expect(MeetingAnalysisPrompt.permitsFutureSuggestion("Ana, não se esqueça de enviar o contrato amanhã."))
        #expect(MeetingAnalysisPrompt.permitsFutureSuggestion("Ana vai revisar o contrato; Bruno vai enviar a proposta."))
    }

    @Test func secondsAreNumericAndInvalidAnchorsAreNotInvented() {
        #expect(MeetingAnalysisPrompt.marker(3_733.25) == "[3733.250 s]")
        #expect(MeetingAnalysisPrompt.marker(.nan) == "[sem timestamp]")
        #expect(MeetingAnalysisPrompt.marker(-1) == "[sem timestamp]")
    }

    @Test func longEntryKeepsEveryWordAndRepeatsItsAnchor() async throws {
        let words = (0..<100).map { "palavra\($0)" }
        let chunks = try await MeetingAnalysisPrompt.chunks(entries: [
            .init(timestamp: 61.25, text: words.joined(separator: " "))
        ], budget: 90, tokenCount: { $0.count })
        #expect(chunks.count > 1)
        #expect(chunks.allSatisfy { $0.count <= 90 && $0.hasPrefix("[61.250 s] ") })
        let restored = chunks.map { $0.replacingOccurrences(of: "[61.250 s] ", with: "") }.joined(separator: " ")
        #expect(restored == words.joined(separator: " "))
    }

    @Test func evidenceMustBelongToTheExactAnchor() {
        let evidence = "[20.000 s] Ana vai enviar a proposta sexta.\n[50.000 s] Não vamos marcar reunião."
        #expect(MeetingAnalysisPrompt.supports(quote: "Ana vai enviar a proposta", timestamp: 20, evidence: evidence))
        #expect(!MeetingAnalysisPrompt.supports(quote: "Ana vai enviar a proposta", timestamp: 50, evidence: evidence))
        #expect(!MeetingAnalysisPrompt.supports(quote: "Ana aprovou orçamento", timestamp: 20, evidence: evidence))
        #expect(!MeetingAnalysisPrompt.supports(quote: "Ana vai enviar", timestamp: nil, evidence: evidence))
        #expect(!MeetingAnalysisPrompt.supports(quote: "Não vamos", timestamp: .infinity, evidence: evidence))
        #expect(MeetingAnalysisPrompt.supports(quote: "Texto sem áudio", timestamp: nil, evidence: "[sem timestamp] Texto sem áudio"))
    }

    @Test func quoteDelimitersAreRemovedWithoutRepairingVerbatimContent() {
        let entries: [MeetingAnalysisPrompt.Entry] = [.init(timestamp: 10, text: "Ana, envie o contrato amanhã.", endTime: 12)]
        #expect(MeetingAnalysisPrompt.verbatimQuote("\"Ana, envie o contrato amanhã.\"") == "Ana, envie o contrato amanhã.")
        #expect(MeetingAnalysisPrompt.match(quote: "“Ana, envie o contrato amanhã.”", claimedTimestamp: nil, entries: entries)?.timestamp == 10)
        #expect(MeetingAnalysisPrompt.match(quote: "\"Ana envie o contrato amanhã.\"", claimedTimestamp: nil, entries: entries) == nil)
        #expect(MeetingAnalysisPrompt.match(quote: "\"Ana, envie o contrato amanhã.", claimedTimestamp: nil, entries: entries) == nil)
        #expect(MeetingAnalysisPrompt.match(quote: "<10.000 s> Ana, envie o contrato amanhã.", claimedTimestamp: nil, entries: entries)?.timestamp == 10)
        #expect(MeetingAnalysisPrompt.match(quote: "<9999.000 s> Ana, envie o contrato amanhã.", claimedTimestamp: nil, entries: entries) == nil)
        #expect(MeetingAnalysisPrompt.match(quote: "<Ana> Ana, envie o contrato amanhã.", claimedTimestamp: nil, entries: entries) == nil)
        #expect(!MeetingAnalysisPrompt.permitsFutureSuggestion(MeetingAnalysisPrompt.verbatimQuote("\"Não envie o contrato.\"")))
    }

    @Test func oversizedSingleWordFailsInsteadOfTruncatingOrExceedingContext() async {
        do {
            _ = try await MeetingAnalysisPrompt.chunks(entries: [.init(timestamp: 0, text: String(repeating: "x", count: 200))],
                budget: 40, tokenCount: { $0.count })
            Issue.record("Entrada excedente foi aceita")
        } catch MeetingAnalysisPrompt.ContextError.entryTooLarge { }
        catch { Issue.record("Erro inesperado: \(error)") }
    }

    @Test func synthesisCannotAuthorizeNewItems() {
        let request = MeetingAnalysisPrompt.request(evidence: "Resumo parcial", synthesis: true)
        #expect(request.contains("devolva items vazio"))
        #expect(MeetingAnalysisPrompt.instructions.contains("tarefa negada"))
        #expect(MeetingAnalysisPrompt.instructions.contains("sem calcular usando a data atual"))
    }

    @Test func negatedActionCannotBecomeNewCommitment() {
        let evidence = "[0.000 s] Não envie o contrato.\n[10.000 s] Ana enviará o contrato amanhã."
        #expect(!MeetingAnalysisPrompt.acceptsItem(kind: "actionItem", text: "Enviar o contrato", quote: "Não envie o contrato.", timestamp: 0, evidence: evidence))
        #expect(!MeetingAnalysisPrompt.acceptsItem(kind: "actionItem", text: "Enviar o contrato", quote: "[0.000 s] Não envie o contrato.", timestamp: 0, evidence: evidence))
        #expect(MeetingAnalysisPrompt.acceptsItem(kind: "keyPoint", text: "Contrato não deve ser enviado", quote: "Não envie o contrato.", timestamp: 0, evidence: evidence))
        #expect(MeetingAnalysisPrompt.acceptsItem(kind: "actionItem", text: "Ana enviará o contrato amanhã", quote: "Ana enviará o contrato amanhã.", timestamp: 10, evidence: evidence))
    }

    @Test func timestampComesFromUniqueVerbatimEvidenceNotLocaleGuess() {
        let evidence = "[10.000 s] Ana enviará o contrato amanhã.\n[50.000 s] Outra discussão."
        #expect(MeetingAnalysisPrompt.match(quote: "[10.000 s] Ana enviará o contrato amanhã.", claimedTimestamp: 10_000, evidence: evidence)?.timestamp == 10)
        #expect(MeetingAnalysisPrompt.match(quote: "Ana enviará o contrato amanhã.", claimedTimestamp: 10_000, evidence: evidence)?.timestamp == 10)
        #expect(MeetingAnalysisPrompt.match(quote: "texto inventado", claimedTimestamp: 10, evidence: evidence) == nil)
        let repeated = "[10.000 s] Combinado.\n[20.000 s] Combinado."
        #expect(MeetingAnalysisPrompt.match(quote: "Combinado.", claimedTimestamp: 10_000, evidence: repeated) == nil)
        #expect(MeetingAnalysisPrompt.match(quote: "Combinado.", claimedTimestamp: 20, evidence: repeated)?.timestamp == 20)
    }

    @Test func quotesCrossRealAdjacentWordRunsAndKeepFirstWordTimestamp() {
        let voice = UUID()
        let entries: [MeetingAnalysisPrompt.Entry] = [
            .init(timestamp: 10, text: "Ana", endTime: 10.2, speakerID: voice),
            .init(timestamp: 10.2, text: "vai", endTime: 10.4, speakerID: voice),
            .init(timestamp: 10.4, text: "enviar", endTime: 10.8, speakerID: voice),
            .init(timestamp: 10.8, text: "o contrato amanhã.", endTime: 12, speakerID: voice)
        ]
        #expect(MeetingAnalysisPrompt.groupedEntries(entries).count == 1)
        #expect(MeetingAnalysisPrompt.match(quote: "enviar o contrato amanhã.", claimedTimestamp: 10, entries: entries)?.timestamp == 10.4)
        #expect(MeetingAnalysisPrompt.match(quote: "Ana vai enviar o contrato amanhã.", claimedTimestamp: 10, entries: entries)?.timestamp == 10)
        #expect(MeetingAnalysisPrompt.match(quote: "Ana vai aprovar o contrato amanhã.", claimedTimestamp: 10, entries: entries) == nil)
    }

    @Test func quoteCannotBridgeSilenceDifferentVoiceOrMissingRealTimeRange() {
        let voice = UUID()
        let first = MeetingAnalysisPrompt.Entry(timestamp: 1, text: "Enviar", endTime: 2, speakerID: voice)
        for next in [
            MeetingAnalysisPrompt.Entry(timestamp: 5, text: "contrato", endTime: 6, speakerID: voice),
            MeetingAnalysisPrompt.Entry(timestamp: 2, text: "contrato", endTime: 3, speakerID: UUID()),
            MeetingAnalysisPrompt.Entry(timestamp: 2, text: "contrato")
        ] {
            #expect(MeetingAnalysisPrompt.groupedEntries([first, next]).count == 2)
            #expect(MeetingAnalysisPrompt.match(quote: "Enviar contrato", claimedTimestamp: 1, entries: [first, next]) == nil)
        }
    }

    @Test func completeSentencesRemainSeparateForIndependentActions() {
        let voice = UUID()
        let entries: [MeetingAnalysisPrompt.Entry] = [
            .init(timestamp: 0, text: "Ana vai enviar o contrato.", endTime: 2, speakerID: voice),
            .init(timestamp: 2, text: "Bruno vai enviar o contrato.", endTime: 4, speakerID: voice)
        ]
        #expect(MeetingAnalysisPrompt.groupedEntries(entries).count == 2)
    }

    @Test func repeatedRunQuoteRemainsAmbiguousWithoutAnExistingAnchor() {
        let entries: [MeetingAnalysisPrompt.Entry] = [
            .init(timestamp: 1, text: "Enviar contrato", endTime: 2),
            .init(timestamp: 5, text: "Enviar contrato", endTime: 6)
        ]
        #expect(MeetingAnalysisPrompt.match(quote: "Enviar contrato", claimedTimestamp: 9, entries: entries) == nil)
        #expect(MeetingAnalysisPrompt.match(quote: "Enviar contrato", claimedTimestamp: 5, entries: entries)?.timestamp == 5)
    }

    @Test func cancelledDecisionDoesNotBecomeCalendarSuggestion() {
        let sources: [AppleOrganizerSuggestionSource] = [
            .init(id: UUID(), kind: .decision, text: "A reunião de amanhã foi cancelada.", dueDate: nil),
            .init(id: UUID(), kind: .decision, text: "Não envie o contrato.", dueDate: nil)
        ]
        #expect(AppleOrganizerSuggestionPolicy.calendarSuggestions(from: sources, defaultStartDate: .now).isEmpty)
        #expect(AppleOrganizerSuggestionPolicy.reminderSuggestions(from: sources, defaultDate: .now).isEmpty)
    }

    @Test func assigneeMustBeExplicitInQuotedEvidence() {
        #expect(MeetingAnalysisPrompt.verifiedAssignee("Ana", quote: "Ana enviará o contrato amanhã.") == "Ana")
        #expect(MeetingAnalysisPrompt.verifiedAssignee("Ana", quote: "Mariana enviará.") == nil)
        #expect(MeetingAnalysisPrompt.verifiedAssignee("eu", quote: "Eu envio amanhã.") == nil)
        #expect(MeetingAnalysisPrompt.verifiedAssignee("Miguel", quote: "Eu envio amanhã.") == nil)
        #expect(MeetingAnalysisPrompt.verifiedAssignee("Combinamos uma reunião sexta às quinze horas", quote: "Combinamos uma reunião sexta às quinze horas.") == nil)
        #expect(MeetingAnalysisPrompt.verifiedAssignee("Combinamos", quote: "Combinamos reunião amanhã.") == nil)
        #expect(MeetingAnalysisPrompt.verifiedAssignee("Ana de Oliveira", quote: "Ana de Oliveira vai enviar contrato.") == "Ana de Oliveira")
    }

    @Test func longMeetingDoesNotLoseLateTaskToFirstTwelveTopics() {
        let topics = (0..<20).map { MeetingAnalysisItemDraft(kind: .topic, text: "Assunto \($0)", sourceTimestamp: Double($0)) }
        let task = MeetingAnalysisItemDraft(kind: .actionItem, text: "Enviar proposta", sourceTimestamp: 100, assignee: "Ana")
        let result = MeetingAnalysisReductionPolicy.merge([
            .init(summary: "Discussão", items: topics), .init(summary: "Encerramento", items: [task])
        ])
        #expect(result.items.count == 21)
        #expect(result.items.first == task)
    }

    @Test func noGlobalTwelveItemCutDiscardsLateCommitments() {
        let tasks = (0..<24).map { MeetingAnalysisItemDraft(kind: .actionItem, text: "Enviar contrato \($0)", sourceTimestamp: Double($0)) }
        let result = MeetingAnalysisReductionPolicy.merge([.init(summary: "Reunião", items: tasks)])
        #expect(result.items == tasks)
        #expect(result.items.last?.text == "Enviar contrato 23")
        #expect(MeetingAnalysisWorkPolicy.maximumItems == 100)
    }

    @Test func paraphrasesNeedSameConcreteObjectAndOrganizerFields() {
        let first = commitment("Enviar contrato", quote: "Enviar contrato amanhã", timestamp: 1, date: "amanhã")
        let paraphrase = commitment("Encaminhar o contrato", quote: "Encaminhar o contrato amanhã", timestamp: 2, date: "amanhã")
        #expect(MeetingCommitmentReconciliationPolicy.canDeduplicate(first, paraphrase))
        #expect(!MeetingCommitmentReconciliationPolicy.canDeduplicate(first,
            commitment("Enviar proposta", quote: "Enviar proposta amanhã", timestamp: 2, date: "amanhã")))
        #expect(!MeetingCommitmentReconciliationPolicy.canDeduplicate(first,
            commitment("Enviar contrato", quote: "Enviar contrato sexta", timestamp: 2, date: "sexta")))
        #expect(!MeetingCommitmentReconciliationPolicy.canDeduplicate(
            commitment("Enviar contrato", quote: "Ana vai enviar contrato", timestamp: 1, assignee: "Ana"),
            commitment("Enviar contrato", quote: "Bruno vai enviar contrato", timestamp: 2, assignee: "Bruno")))
    }

    @Test func sameAnchorTaskIsCoalescedOnlyWithExplicitLinkedAcknowledgement() {
        let original = commitment("Enviar contrato", quote: "Ana, envie o contrato amanhã.", timestamp: 10, date: "amanhã", assignee: "Ana")
        var reply = commitment("Enviar contrato", quote: "Ana respondeu: combinado, eu envio amanhã.", timestamp: 10, assignee: "Ana")
        reply.organizer = .make(intent: "none", kind: "actionItem", quote: reply.quote,
            dateText: nil, startTimeText: nil, endTimeText: nil, location: nil, context: nil)
        #expect(MeetingCommitmentReconciliationPolicy.coalesceExactAnchoredDuplicates([original, reply]) == [original])
        #expect(MeetingCommitmentReconciliationPolicy.coalesceExactAnchoredDuplicates([reply, original]) == [original])
        var independent = reply
        independent.quote = "Ana fará outro envio amanhã."
        #expect(MeetingCommitmentReconciliationPolicy.coalesceExactAnchoredDuplicates([original, independent]).count == 2)
        var changed = reply
        changed.quote = "Ana respondeu: combinado, eu envio sexta."
        #expect(MeetingCommitmentReconciliationPolicy.coalesceExactAnchoredDuplicates([original, changed]).count == 2)
        var otherOwner = reply
        otherOwner.assignee = "Bruno"
        #expect(MeetingCommitmentReconciliationPolicy.coalesceExactAnchoredDuplicates([original, otherOwner]).count == 2)
    }

    @Test func cancellationNeedsLaterRealEvidenceAndSameAction() {
        let original = MeetingCommitmentRecord(id: 0, item: commitment("Enviar contrato", quote: "Vamos enviar o contrato", timestamp: 1), state: .active)
        let cancellation = MeetingCommitmentRecord(id: 1, item: commitment("Enviar contrato", quote: "O envio do contrato foi cancelado", timestamp: 9), state: .cancelled)
        let evidence = "[9.000 s] O envio do contrato foi cancelado"
        #expect(MeetingCommitmentReconciliationPolicy.accepts(relation: "withdrawn", current: cancellation, previous: original,
            quote: "O envio do contrato foi cancelado", timestamp: 9, evidence: evidence))
        #expect(!MeetingCommitmentReconciliationPolicy.accepts(relation: "withdrawn", current: cancellation, previous: original,
            quote: "A reunião foi cancelada", timestamp: 9, evidence: evidence))
        let unrelated = MeetingCommitmentRecord(id: 2, item: commitment("Enviar proposta", quote: "Vamos enviar proposta", timestamp: 1), state: .active)
        #expect(!MeetingCommitmentReconciliationPolicy.accepts(relation: "withdrawn", current: cancellation, previous: unrelated,
            quote: "O envio do contrato foi cancelado", timestamp: 9, evidence: evidence))
        let later = MeetingCommitmentRecord(id: 3, item: commitment("Enviar contrato", quote: "Vamos enviar contrato", timestamp: 15), state: .active)
        #expect(!MeetingCommitmentReconciliationPolicy.accepts(relation: "withdrawn", current: cancellation, previous: later,
            quote: "O envio do contrato foi cancelado", timestamp: 9, evidence: evidence))
    }

    @Test func croppedQuoteCannotTurnDenialOfCancellationIntoCancellation() {
        let original = MeetingCommitmentRecord(id: 0, item: commitment("Enviar contrato", quote: "Enviar contrato", timestamp: 1), state: .active)
        let current = MeetingCommitmentRecord(id: 1, item: commitment("Enviar contrato", quote: "Não vamos cancelar o envio do contrato", timestamp: 9), state: .cancelled)
        #expect(!MeetingCommitmentReconciliationPolicy.accepts(relation: "withdrawn", current: current, previous: original,
            quote: "cancelar o envio do contrato", timestamp: 9, evidence: "[9.000 s] Não vamos cancelar o envio do contrato"))
    }

    @Test func rescheduleNeedsExplicitChangeRatherThanAnotherSeparateTask() {
        let original = MeetingCommitmentRecord(id: 0, item: commitment("Enviar contrato", quote: "Enviar contrato amanhã", timestamp: 1, date: "amanhã"), state: .active)
        let updated = MeetingCommitmentRecord(id: 1, item: commitment("Enviar contrato", quote: "O envio do contrato fica para sexta", timestamp: 9, date: "sexta"), state: .updated)
        #expect(MeetingCommitmentReconciliationPolicy.accepts(relation: "replaced", current: updated, previous: original,
            quote: "O envio do contrato fica para sexta", timestamp: 9, evidence: "[9.000 s] O envio do contrato fica para sexta"))
        let separate = MeetingCommitmentRecord(id: 2, item: commitment("Enviar contrato", quote: "Enviar contrato sexta", timestamp: 9, date: "sexta"), state: .active)
        #expect(!MeetingCommitmentReconciliationPolicy.accepts(relation: "replaced", current: separate, previous: original,
            quote: "Enviar contrato sexta", timestamp: 9, evidence: "[9.000 s] Enviar contrato sexta"))
    }

    @Test func modelTimeoutFencesLateReplyAndDoesNotStartAnotherRequest() async throws {
        let gate = MeetingModelExecutionGate(), latch = AnalysisModelTestLatch()
        let caller = Task {
            try await MeetingModelExecution.perform(timeout: .milliseconds(30), gate: gate) { await latch.hold() }
        }
        await latch.waitUntilStarted()
        do { _ = try await caller.value; Issue.record("Resposta tardia foi aceita") }
        catch MeetingAnalysisWorkError.modelTimeout { }
        #expect(await gate.isBusy)
        do {
            _ = try await MeetingModelExecution.perform(timeout: .seconds(1), gate: gate) { "outra solicitação" }
            Issue.record("Outra solicitação concorreu com a operação que ignorou cancelamento")
        } catch MeetingAnalysisWorkError.modelStillFinishing { }
        await latch.release()
        let deadline = ContinuousClock.now + .seconds(1)
        while await gate.isBusy, ContinuousClock.now < deadline { await Task.yield() }
        #expect(!(await gate.isBusy))
        let fresh = try await MeetingModelExecution.perform(gate: gate) { "nova resposta" }
        #expect(fresh == "nova resposta")
    }

    @Test func callerCancellationReturnsEvenWhenModelIgnoresCancellation() async throws {
        let gate = MeetingModelExecutionGate(), latch = AnalysisModelTestLatch()
        let caller = Task { try await MeetingModelExecution.perform(gate: gate) { await latch.hold() } }
        await latch.waitUntilStarted()
        caller.cancel()
        do { _ = try await caller.value; Issue.record("Cancelamento do chamador foi ignorado") }
        catch is CancellationError { }
        #expect(await gate.isBusy)
        await latch.release()
        let deadline = ContinuousClock.now + .seconds(1)
        while await gate.isBusy, ContinuousClock.now < deadline { await Task.yield() }
        #expect(!(await gate.isBusy))
    }

    private func commitment(_ title: String, quote: String, timestamp: Double,
                            date: String? = nil, assignee: String? = nil) -> MeetingStructuredItem {
        .init(kind: "actionItem", text: title, quote: quote, timestamp: timestamp, assignee: assignee,
            organizer: .make(intent: "task", kind: "actionItem", quote: quote, dateText: date,
                startTimeText: nil, endTimeText: nil, location: nil, context: nil))
    }
}

/// A continuação deliberadamente ignora Task.cancel(), como uma API externa
/// pode fazer. Somente release() encerra o trabalho, permitindo provar o fence.
private actor AnalysisModelTestLatch {
    private var continuation: CheckedContinuation<String, Never>?
    private var observers: [CheckedContinuation<Void, Never>] = []
    private var started = false
    func hold() async -> String {
        started = true
        for observer in observers { observer.resume() }
        observers.removeAll()
        return await withCheckedContinuation { continuation = $0 }
    }
    func waitUntilStarted() async {
        if started { return }
        await withCheckedContinuation { observers.append($0) }
    }
    func release() { continuation?.resume(returning: "resposta antiga"); continuation = nil }
}
