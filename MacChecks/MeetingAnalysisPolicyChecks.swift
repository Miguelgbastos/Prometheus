import Foundation

private actor TokenCounterProbe {
    var count = 0
    func tokens(_ text: String) -> Int { count += 1; return text.count }
    func calls() -> Int { count }
}

/// Avalia somente políticas determinísticas. Não invoca um modelo de IA,
/// EventKit, CloudKit nem lê gravações reais.
@main struct MeetingAnalysisPolicyChecks {
    static func main() async throws {
        for invalid in ["[1]", "[null]", "{\"summary\":\"texto\"}", "true", "123", "\"texto\"", "```json\n[]\n```"] {
            try expect(!MeetingSummaryQualityPolicy.isUsable(invalid), "JSON passou como resumo em prosa")
        }
        try expect(MeetingSummaryQualityPolicy.isUsable("Foram discutidos 3 requisitos."), "Resumo válido foi rejeitado")
        let summaryRequest = MeetingAnalysisPrompt.summaryRequest(evidence: "Notas sintéticas")
        try expect(!summaryRequest.contains("items vazio"), "Síntese pede um campo fora do schema de resumo")
        try expect(MeetingAnalysisPrompt.summaryInstructions.contains("prosa"), "Síntese sem formato de resumo")

        // hasMore incorreto em uma folha de uma nota não provoca outra árvore
        // de extração. Saturação real continua dividindo sem cortar listas.
        try expect(!MeetingAnalysisWorkPolicy.needsSubdivision(itemCount: 1), "Subdividiu resposta sem saturação")
        try expect(MeetingAnalysisWorkPolicy.needsSubdivision(itemCount: 6), "Ignorou limite estrutural da resposta")
        let now = ContinuousClock.now
        try expect(MeetingAnalysisWorkPolicy.maximumDuration(audioDuration: 378) == .seconds(600), "Prazo curto incorreto")
        try expect(MeetingAnalysisWorkPolicy.maximumDuration(audioDuration: 5_400) == .seconds(1_800), "Prazo longo sem teto")
        try expect(MeetingAnalysisWorkPolicy.maximumDuration(audioDuration: .infinity) == .seconds(600), "Duração inválida sem limite")
        try MeetingAnalysisWorkPolicy.checkDeadline(now + .seconds(1), now: now)
        do { try MeetingAnalysisWorkPolicy.checkDeadline(now, now: now); throw Failure(message: "Prazo expirado aceito") }
        catch MeetingAnalysisWorkError.analysisDeadline {}
        let counter = TokenCounterProbe()
        let manyEntries = (0..<1_000).map { MeetingAnalysisPrompt.Entry(timestamp: Double($0), text: "fala número \($0)") }
        let batches = try await MeetingAnalysisPrompt.chunks(entries: manyEntries, budget: 2_000) { await counter.tokens($0) }
        let calls = await counter.calls()
        try expect(calls < 100 && batches.allSatisfy { $0.count <= 2_000 }, "Tokenização por run ou contexto excedido")
        let reconstructed = batches.joined(separator: "\n")
        try expect(reconstructed == manyEntries.map { $0.prefix + $0.text }.joined(separator: "\n"), "Perdeu fala ou timestamp")
        let voice = UUID()
        let entries: [MeetingAnalysisPrompt.Entry] = [
            .init(timestamp: 10, text: "Ana", endTime: 10.2, speakerID: voice),
            .init(timestamp: 10.2, text: "vai", endTime: 10.4, speakerID: voice),
            .init(timestamp: 10.4, text: "enviar", endTime: 10.8, speakerID: voice),
            .init(timestamp: 10.8, text: "o contrato amanhã.", endTime: 12, speakerID: voice)
        ]
        try expect(MeetingAnalysisPrompt.groupedEntries(entries).count == 1, "Agrupamento não preservou uma frase contígua")
        try expect(MeetingAnalysisPrompt.match(quote: "enviar o contrato amanhã.", claimedTimestamp: 10, entries: entries)?.timestamp == 10.4, "Âncora não corresponde à primeira palavra citada")
        try expect(MeetingAnalysisPrompt.match(quote: "Ana vai aprovar o contrato amanhã.", claimedTimestamp: 10, entries: entries) == nil, "Citação inventada foi aceita")
        for next in [MeetingAnalysisPrompt.Entry(timestamp: 5, text: "contrato", endTime: 6, speakerID: voice),
                     .init(timestamp: 2, text: "contrato", endTime: 3, speakerID: UUID()),
                     .init(timestamp: 2, text: "contrato")] {
            let first = MeetingAnalysisPrompt.Entry(timestamp: 1, text: "Enviar", endTime: 2, speakerID: voice)
            try expect(MeetingAnalysisPrompt.match(quote: "Enviar contrato", claimedTimestamp: 1, entries: [first, next]) == nil,
                "Citação atravessou silêncio, outra voz ou intervalo sem tempo real")
        }
        let original = record(0, title: "Enviar contrato", quote: "Vamos enviar o contrato", time: 1)
        let cancelled = record(1, title: "Enviar contrato", quote: "O envio do contrato foi cancelado", time: 9, state: .cancelled)
        try expect(accepts("withdrawn", current: cancelled, previous: original), "Cancelamento posterior comprovado foi rejeitado")
        let unrelated = record(2, title: "Enviar proposta", quote: "Vamos enviar proposta", time: 1)
        try expect(!accepts("withdrawn", current: cancelled, previous: unrelated), "Cancelamento afetou outro objeto")
        let denial = record(3, title: "Enviar contrato", quote: "Não vamos cancelar o envio do contrato", time: 9, state: .cancelled)
        try expect(!accepts("withdrawn", current: denial, previous: original), "Negação do cancelamento removeu a tarefa")
        let future = record(4, title: "Enviar contrato", quote: "Vamos enviar contrato", time: 15)
        try expect(!accepts("withdrawn", current: cancelled, previous: future), "Cancelamento anterior retirou uma ação posterior")
        let paraphrase = record(5, title: "Encaminhar o contrato", quote: "Vamos encaminhar o contrato", time: 2)
        try expect(MeetingCommitmentReconciliationPolicy.canDeduplicate(original.item, paraphrase.item), "Paráfrase conservadora não reconhecida")
        let ana = record(6, title: "Enviar contrato", quote: "Ana vai enviar contrato", time: 1, assignee: "Ana")
        let bruno = record(7, title: "Enviar contrato", quote: "Bruno vai enviar contrato", time: 2, assignee: "Bruno")
        try expect(!MeetingCommitmentReconciliationPolicy.canDeduplicate(ana.item, bruno.item), "Responsáveis distintos foram mesclados")
        let words = (0..<150).map { "palavra\($0)" }
        let chunks = try await MeetingAnalysisPrompt.chunks(entries: [.init(timestamp: 1, text: words.joined(separator: " "))], budget: 90, tokenCount: { $0.count })
        let restored = chunks.map { $0.replacingOccurrences(of: "[1.000 s] ", with: "") }.joined(separator: " ")
        try expect(restored == words.joined(separator: " "), "Divisão perdeu conteúdo")
        try await modelFenceChecks()
        print("PASS: 13 avaliações de evidência/reconciliação e dois cenários de timeout/cancelamento com modelo simulado que ignora cancelamento. Inferência Apple não avaliada neste runner.")
    }

    private static func record(_ id: Int, title: String, quote: String, time: Double,
                               state: MeetingCommitmentState = .active, assignee: String? = nil) -> MeetingCommitmentRecord {
        .init(id: id, item: .init(kind: "actionItem", text: title, quote: quote, timestamp: time, assignee: assignee,
            organizer: .make(intent: "task", kind: "actionItem", quote: quote, dateText: nil,
                startTimeText: nil, endTimeText: nil, location: nil, context: nil)), state: state)
    }

    private static func accepts(_ relation: String, current: MeetingCommitmentRecord, previous: MeetingCommitmentRecord) -> Bool {
        MeetingCommitmentReconciliationPolicy.accepts(relation: relation, current: current, previous: previous,
            quote: current.item.quote, timestamp: current.item.timestamp,
            evidence: MeetingAnalysisPrompt.marker(current.item.timestamp) + " " + current.item.quote)
    }

    private static func expect(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(message: message) }
    }

    private static func modelFenceChecks() async throws {
        let gate = MeetingModelExecutionGate(), latch = ModelPolicyLatch()
        let caller = Task { try await MeetingModelExecution.perform(timeout: .milliseconds(30), gate: gate) { await latch.hold() } }
        await latch.waitUntilStarted()
        do { _ = try await caller.value; throw Failure(message: "Timeout aceitou resposta tardia") }
        catch MeetingAnalysisWorkError.modelTimeout { }
        try expect(await gate.isBusy, "Solicitação não cooperativa perdeu sua reserva")
        do {
            _ = try await MeetingModelExecution.perform(gate: gate) { "outra" }
            throw Failure(message: "Outra geração começou antes de a anterior terminar")
        } catch MeetingAnalysisWorkError.modelStillFinishing { }
        await latch.release()
        let deadline = ContinuousClock.now + .seconds(1)
        while await gate.isBusy, ContinuousClock.now < deadline { await Task.yield() }
        try expect(!(await gate.isBusy), "Reserva não foi liberada quando o modelo realmente terminou")
        let fresh = try await MeetingModelExecution.perform(gate: gate) { "resposta nova" }
        try expect(fresh == "resposta nova", "Resposta antiga contaminou geração nova")

        let cancelledGate = MeetingModelExecutionGate(), cancelledLatch = ModelPolicyLatch()
        let cancelledCaller = Task { try await MeetingModelExecution.perform(gate: cancelledGate) { await cancelledLatch.hold() } }
        await cancelledLatch.waitUntilStarted()
        cancelledCaller.cancel()
        do { _ = try await cancelledCaller.value; throw Failure(message: "Chamador cancelado recebeu resultado") }
        catch is CancellationError { }
        try expect(await cancelledGate.isBusy, "Cancelamento soltou reserva de modelo ainda ativo")
        await cancelledLatch.release()
        let cancelledDeadline = ContinuousClock.now + .seconds(1)
        while await cancelledGate.isBusy, ContinuousClock.now < cancelledDeadline { await Task.yield() }
        try expect(!(await cancelledGate.isBusy), "Reserva cancelada permaneceu após término")
    }
    private struct Failure: Error { let message: String }
}

private actor ModelPolicyLatch {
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
