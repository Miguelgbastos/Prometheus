import Foundation

actor PlannedMacAnalyzer: MacMeetingAnalyzing {
    enum Mode: Sendable { case success, fail, slow }
    let mode: Mode
    private var count = 0
    init(_ mode: Mode = .success) { self.mode = mode }
    func calls() -> Int { count }
    func refine(transcript: CloudTranscript, profile: MacRefinementProfile) async throws -> CloudMeetingAnalysis {
        count += 1
        if mode == .fail { throw URLError(.cannotDecodeContentData) }
        if mode == .slow { try await Task.sleep(for: .seconds(10)) }
        return .init(id: UUID(), summary: "Resumo sintético do texto do Mac", items: [
            .init(id: UUID(), kind: "actionItem", text: "Revisar o plano",
                sourceTimestamp: transcript.segments[0].startTime, assignee: nil, dueDate: nil)
        ])
    }
}

@main struct MacAnalysisChecks {
    @MainActor static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("prometheus-analysis-checks-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let envelope = CloudRecordingEnvelope(schemaVersion: 2, recordingID: UUID(), title: "Fixture",
            createdAt: .now, startedAt: nil, endedAt: nil, duration: 10, state: "completed", notes: "",
            languageIdentifier: "pt-BR", captureSessionID: nil,
            audio: .init(format: "m4a", totalBytes: 0, duration: 10, checksum: "fixture", artifacts: []),
            transcript: nil, speakers: [], analysis: nil)
        let checkpoint = MacTranscriptionCheckpoint(schemaVersion: 1, recordingID: envelope.id, transcriptID: UUID(),
            sourceAudio: envelope.audio, sourceTranscriptID: nil, localeIdentifier: "pt-BR", engineVersion: "fixture",
            duration: 10, chunks: [[.init(id: UUID(), startTime: 1, endTime: 4, text: "Revisar o plano", speakerID: nil, confidence: nil)]],
            isComplete: true)
        let store = MacTranscriptionStore(root: root.appendingPathComponent("success"))
        try await store.save(checkpoint)
        let analyzer = PlannedMacAnalyzer()
        let coordinator = MacTranscriptionCoordinator(store: store, analyzer: analyzer)
        await coordinator.load(envelope)
        coordinator.analyze(envelope)
        try await wait(coordinator)
        let saved = try await MacTranscriptionStore(root: root.appendingPathComponent("success")).load(for: envelope)
        precondition(saved?.analysis?.items.count == 1 && saved?.transcriptID == checkpoint.transcriptID)
        precondition(saved?.transcript == checkpoint.transcript)
        coordinator.analyze(envelope)
        let calls = await analyzer.calls()
        precondition(calls == 1) // resultado completo não dispara outra IA
        let afterRestartAnalyzer = PlannedMacAnalyzer()
        let afterRestart = MacTranscriptionCoordinator(store: MacTranscriptionStore(root: root.appendingPathComponent("success")),
            analyzer: afterRestartAnalyzer)
        await afterRestart.load(envelope)
        afterRestart.analyze(envelope)
        let restartCalls = await afterRestartAnalyzer.calls()
        precondition(restartCalls == 0 && afterRestart.checkpoints[envelope.id]?.analysis == saved?.analysis)

        for mode: PlannedMacAnalyzer.Mode in [.fail, .slow] {
            let failedStore = MacTranscriptionStore(root: root.appendingPathComponent(mode == .fail ? "failed" : "canceled"))
            try await failedStore.save(checkpoint)
            let model = MacTranscriptionCoordinator(store: failedStore, analyzer: PlannedMacAnalyzer(mode))
            await model.load(envelope)
            model.analyze(envelope)
            if mode == .slow { model.cancel() }
            try await wait(model)
            let preserved = try await failedStore.load(for: envelope)
            precondition(preserved == checkpoint)
            precondition(model.errors[envelope.id] != nil)
        }
        print("PASS: resumo vinculado ao texto do Mac; persistência; nenhuma retranscrição; resultado reutilizado; falha e cancelamento preservam a transcrição.")
    }

    @MainActor static func wait(_ model: MacTranscriptionCoordinator) async throws {
        for _ in 0..<100 {
            if model.analyzingRecordingID == nil { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        preconditionFailure("Análise não terminou no prazo do teste")
    }
}
