import Foundation

actor SettingsServer: UserSettingsTransport {
    var document = UserSettingsDocument()
    var requests: [[UserSettingsEdit]] = []
    var failing = false
    var hold = false
    private var continuation: CheckedContinuation<Void, Never>?
    private var waiting: [CheckedContinuation<Void, Never>] = []
    func configure(_ configuration: MeetingAnalysisConfiguration) { document.configuration = configuration }
    func fail(_ value: Bool) { failing = value }
    func pause() { hold = true }
    func waitForRequest() async {
        if continuation != nil { return }
        await withCheckedContinuation { waiting.append($0) }
    }
    func release() { hold = false; continuation?.resume(); continuation = nil }
    func snapshot() -> UserSettingsDocument { document }
    func count() -> Int { requests.count }
    func firstRequest() -> [UserSettingsEdit]? { requests.first }
    func exchange(_ edits: [UserSettingsEdit]) async throws -> UserSettingsDocument {
        requests.append(edits)
        if hold {
            await withCheckedContinuation { continuation = $0
                for observer in waiting { observer.resume() }; waiting.removeAll()
            }
        }
        if failing { throw URLError(.notConnectedToInternet) }
        for edit in edits { try document.apply(edit) }
        return document
    }
}

@main struct UserSettingsChecks {
    static func main() async throws {
        var verified = 0
        func require(_ value: Bool, _ message: String) throws {
            guard value else { throw Failure(message: message) }
            verified += 1
        }
        let suiteA = "prometheus-checks-user-settings-" + UUID().uuidString
        let suiteB = "prometheus-checks-user-settings-" + UUID().uuidString
        let defaultsA = UserDefaults(suiteName: suiteA)!, defaultsB = UserDefaults(suiteName: suiteB)!
        defer { defaultsA.removePersistentDomain(forName: suiteA); defaultsB.removePersistentDomain(forName: suiteB) }
        defaultsA.set("microphone-fixture", forKey: "microphone")
        defaultsA.set(false, forKey: "macCloudSyncEnabled")
        let server = SettingsServer()
        await server.configure(.init(outputLanguage: .english, template: .executive))
        let a = UserSettingsStore(defaults: defaultsA, transport: server)
        try require(a.configuration == .init(), "default configuration")
        await a.synchronize(enabled: false)
        try require(await server.count() == 0, "paused sync contacted network")
        await a.synchronize(enabled: true)
        try require(a.configuration.outputLanguage == .english && a.configuration.template == .executive, "remote preferences were overwritten by new-device defaults")
        try require(await server.firstRequest()?.isEmpty == true, "default values uploaded without edit")
        try require(defaultsA.string(forKey: "microphone") == "microphone-fixture" && defaultsA.bool(forKey: "macCloudSyncEnabled") == false, "device settings were overwritten")
        let b = UserSettingsStore(defaults: defaultsB, transport: server)
        a.setLanguage(.spanish)
        b.setTemplate(.actions)
        await a.synchronize(enabled: true)
        await b.synchronize(enabled: true)
        await a.synchronize(enabled: true)
        try require(a.configuration == b.configuration && a.configuration.outputLanguage == .spanish && a.configuration.template == .actions, "different offline fields lost")
        await server.fail(true)
        a.setLanguage(.portuguese)
        await a.synchronize(enabled: true)
        let reopened = UserSettingsStore(defaults: defaultsA, transport: server)
        try require(reopened.configuration.outputLanguage == .portuguese, "offline edit not persisted")
        await server.fail(false)
        await reopened.synchronize(enabled: true)
        try require(await server.snapshot().configuration.outputLanguage == .portuguese, "pending edit lost on restart")
        await server.pause()
        reopened.setLanguage(.english)
        let inflight = Task { await reopened.synchronize(enabled: true) }
        await server.waitForRequest()
        reopened.setLanguage(.spanish)
        await server.release()
        await inflight.value
        try require(reopened.configuration.outputLanguage == .spanish, "late reply replaced a newer local edit")
        await reopened.synchronize(enabled: true)
        try require(await server.snapshot().configuration.outputLanguage == .spanish, "new edit was acknowledged by stale reply")
        let encoded = try JSONEncoder().encode(await server.snapshot())
        try require(!String(decoding: encoded, as: UTF8.self).contains("microphone") && !String(decoding: encoded, as: UTF8.self).contains("macCloudSyncEnabled"), "device settings entered cloud payload")
        let future = Data(#"{"schemaVersion":2,"configuration":{"schemaVersion":1,"outputLanguage":"en-US","template":"meeting"},"pending":[]}"#.utf8)
        defaultsB.set(future, forKey: "prometheus.user-settings.v1")
        let incompatible = UserSettingsStore(defaults: defaultsB, transport: server)
        let before = await server.count()
        incompatible.setLanguage(.spanish)
        await incompatible.synchronize(enabled: true)
        let after = await server.count()
        try require(defaultsB.data(forKey: "prometheus.user-settings.v1") == future && after == before, "future local cache overwritten or uploaded")
        for bad in [#"{"schemaVersion":2,"configuration":{"schemaVersion":1,"outputLanguage":"en-US","template":"meeting"}}"#,
                    #"{"schemaVersion":1,"configuration":{"schemaVersion":2,"outputLanguage":"en-US","template":"meeting"}}"#,
                    #"{"schemaVersion":1,"configuration":{"schemaVersion":1,"outputLanguage":"arbitrary instructions","template":"meeting"}}"#] {
            do { _ = try UserSettingsDocument.decode(Data(bad.utf8)); throw Failure(message: "invalid remote accepted") }
            catch is Failure { throw Failure(message: "invalid remote accepted") }
            catch { verified += 1 }
        }
        for language in AnalysisOutputLanguage.allCases {
            for template in AnalysisTemplate.allCases {
                let config = MeetingAnalysisConfiguration(outputLanguage: language, template: template)
                let restored = try JSONDecoder().decode(MeetingAnalysisConfiguration.self, from: JSONEncoder().encode(config))
                let prompt = config.instructions(MeetingAnalysisPrompt.pipelineInstructions)
                try require(restored == config && prompt.contains(template.guidance) && prompt.contains(config.versionTag)
                    && prompt.contains("Preserve evidenceQuote") && prompt.contains("não remova compromissos válidos"), "configuration lost constraints")
                if language != .portuguese { try require(!prompt.contains("Escreva em português."), "contradictory output languages") }
            }
        }
        print("PASS: \(verified) controles de preferências globais: defaults, pausa, campos independentes, offline/reabertura, resposta tardia, payload limitado, schema e nove configurações de análise. Nuvem simulada; nenhum dado pessoal ou EventKit.")
    }
    struct Failure: Error { let message: String }
}
