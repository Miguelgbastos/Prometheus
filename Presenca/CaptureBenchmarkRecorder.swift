import AVFAudio
import Foundation
import UIKit

/// Artefato de diagnóstico local para o Gate A. Ele mede exatamente o caminho
/// que o produto usa hoje: um arquivo AAC/M4A contínuo gravado por
/// `AVAudioRecorder`. Não participa da biblioteca, SwiftData ou processamento.
@MainActor
final class CaptureBenchmarkRecorder {
    enum Scenario: String, CaseIterable, Codable, Sendable, Equatable {
        case adHoc
        case twoMinutes
        case fiveMinutes
        case tenMinutes
        case twoHoursLocked

        nonisolated var minimumDuration: TimeInterval? {
            switch self {
            case .adHoc: nil
            case .twoMinutes: 2 * 60
            case .fiveMinutes: 5 * 60
            case .tenMinutes: 10 * 60
            case .twoHoursLocked: 2 * 60 * 60
            }
        }

        nonisolated var requiresBackgroundRoundTrip: Bool {
            self == .twoHoursLocked
        }

        nonisolated static func from(arguments: [String]) -> Scenario {
            guard let index = arguments.firstIndex(of: "-captureBenchmarkScenario"),
                  arguments.indices.contains(index + 1) else { return Scenario.adHoc }
            return switch arguments[index + 1].lowercased() {
            case "2m", "two-minutes": Scenario.twoMinutes
            case "5m", "five-minutes": Scenario.fiveMinutes
            case "10m", "ten-minutes": Scenario.tenMinutes
            case "2h", "two-hours-locked": Scenario.twoHoursLocked
            default: Scenario.adHoc
            }
        }
    }

    enum AssessmentOutcome: String, Codable, Sendable, Equatable {
        case captured
        case passed
        case incomplete
    }

    /// Identifica o ambiente que realmente produziu a evidência do Gate A.
    /// O relatório continua local e não inclui conteúdo do áudio.
    struct RuntimeEnvironment: Codable, Sendable, Equatable {
        let deviceModelIdentifier: String
        let operatingSystem: String
        let appVersion: String
        let appBuild: String
    }

    struct CaptureConfiguration: Codable, Sendable, Equatable {
        let format: String
        let sampleRate: Double
        let channelCount: Int
        let bitRate: Int
    }

    struct AudioSummary: Codable, Sendable, Equatable {
        let fileName: String
        let duration: TimeInterval
        let fileSizeBytes: Int64
    }

    /// Registra a rota efetivamente escolhida pelo sistema. Isso é essencial
    /// para validar em device físico se uma gravação longa usou o microfone
    /// esperado, inclusive após conectar ou remover um acessório Bluetooth.
    struct AudioRoute: Codable, Sendable, Equatable {
        struct Port: Codable, Sendable, Equatable {
            let name: String
            let type: String

            init(name: String, type: String) {
                self.name = name
                self.type = type
            }

            @MainActor
            init(_ description: AVAudioSessionPortDescription) {
                self.init(name: description.portName, type: description.portType.rawValue)
            }
        }

        let input: Port?
        let outputs: [Port]

        init(input: Port?, outputs: [Port]) {
            self.input = input
            self.outputs = outputs
        }

        @MainActor
        static func current(session: AVAudioSession = .sharedInstance()) -> AudioRoute {
            let route = session.currentRoute
            return AudioRoute(
                input: route.inputs.first.map(Port.init),
                outputs: route.outputs.map(Port.init)
            )
        }

        static let unavailable = AudioRoute(input: nil, outputs: [])
    }

    struct Event: Codable, Sendable, Equatable {
        let occurredAt: Date
        let name: String
        let route: AudioRoute
    }

    struct Sample: Codable, Sendable, Equatable {
        let capturedAt: Date
        let recordedDuration: TimeInterval
        let batteryLevel: Float
        let isOnExternalPower: Bool
        let thermalState: String
        let freeStorage: Int64
        let lowPowerModeEnabled: Bool
        let isOnWiFi: Bool
        let processResidentMemoryBytes: Int64
        let processCPUPercent: Double
        let audioRoute: AudioRoute

        init(
            capturedAt: Date,
            recordedDuration: TimeInterval,
            batteryLevel: Float,
            isOnExternalPower: Bool = false,
            thermalState: String,
            freeStorage: Int64,
            lowPowerModeEnabled: Bool,
            isOnWiFi: Bool = false,
            processResidentMemoryBytes: Int64,
            processCPUPercent: Double,
            audioRoute: AudioRoute
        ) {
            self.capturedAt = capturedAt
            self.recordedDuration = recordedDuration
            self.batteryLevel = batteryLevel
            self.isOnExternalPower = isOnExternalPower
            self.thermalState = thermalState
            self.freeStorage = freeStorage
            self.lowPowerModeEnabled = lowPowerModeEnabled
            self.isOnWiFi = isOnWiFi
            self.processResidentMemoryBytes = processResidentMemoryBytes
            self.processCPUPercent = processCPUPercent
            self.audioRoute = audioRoute
        }
    }

    /// Resumo calculado a partir das amostras, para que o Gate A seja
    /// verificável sem inferir dados manualmente de uma sequência longa.
    struct Metrics: Codable, Sendable, Equatable {
        let batteryStart: Float?
        let batteryEnd: Float?
        /// Valor positivo significa consumo; negativo significa ganho de carga.
        let batteryDeltaPerHour: Float?
        let highestThermalState: String
        let averageProcessCPUPercent: Double
        let peakProcessCPUPercent: Double
        let averageResidentMemoryBytes: Int64
        let peakResidentMemoryBytes: Int64
        let enteredBackground: Bool
        let returnedToForeground: Bool
        /// Soma dos intervalos completos em segundo plano. O timer pode ser
        /// suspenso com a tela bloqueada, então os eventos são a evidência.
        let totalBackgroundDuration: TimeInterval
        /// Maior intervalo contínuo em segundo plano, usado no cenário longo.
        let longestBackgroundDuration: TimeInterval
        /// Indica que a captura foi encerrada enquanto permanecia em segundo
        /// plano, por exemplo pelo botão da Atividade Ao Vivo.
        let endedWhileInBackground: Bool
        let interruptionCount: Int
        let routeChangeCount: Int
    }

    /// Checkpoint independente do áudio, mantido enquanto a captura está em
    /// andamento. Ele permite investigar um encerramento inesperado sem tocar
    /// no arquivo original, que permanece a fonte de verdade da gravação.
    struct Checkpoint: Codable, Sendable, Equatable {
        let schemaVersion: Int
        let sessionID: UUID
        let startedAt: Date
        let capture: CaptureConfiguration
        let initialRoute: AudioRoute
        let samples: [Sample]
        let interruptions: [String]
        let events: [Event]
    }

    struct Assessment: Codable, Sendable, Equatable {
        let outcome: AssessmentOutcome
        let unmetCriteria: [String]
    }

    struct Report: Codable, Sendable, Equatable {
        let schemaVersion: Int
        let sessionID: UUID
        let startedAt: Date
        let endedAt: Date
        let scenario: Scenario
        let environment: RuntimeEnvironment
        let capture: CaptureConfiguration
        let audio: AudioSummary
        let initialRoute: AudioRoute
        let finalRoute: AudioRoute
        let samples: [Sample]
        let interruptions: [String]
        let events: [Event]
        let metrics: Metrics
        let assessment: Assessment
    }

    private let enabled: Bool
    private let outputDirectory: URL?
    private let scenario: Scenario
    private var sessionID: UUID?
    private var startedAt: Date?
    private var capture: CaptureConfiguration?
    private var samples: [Sample] = []
    private var interruptions: [String] = []
    private var events: [Event] = []
    private var lastSampleAt: Date?
    private var checkpointURL: URL?

    init(
        enabled: Bool = ProcessInfo.processInfo.arguments.contains("-captureBenchmark"),
        outputDirectory: URL? = nil,
        arguments: [String] = ProcessInfo.processInfo.arguments
    ) {
        self.enabled = enabled
        self.outputDirectory = outputDirectory
        self.scenario = Scenario.from(arguments: arguments)
    }

    func start(
        sessionID: UUID,
        capture: CaptureConfiguration,
        resources: ResourceMonitor,
        route: AudioRoute = .unavailable
    ) {
        guard enabled else { return }
        self.sessionID = sessionID
        startedAt = .now
        self.capture = capture
        samples = []
        interruptions = []
        events = []
        lastSampleAt = nil
        recordEvent("recordingStarted", route: route)
        record(recordedDuration: 0, resources: resources, route: route, force: true)
        persistCheckpoint()
    }

    func record(
        recordedDuration: TimeInterval,
        resources: ResourceMonitor,
        route: AudioRoute = .unavailable,
        force: Bool = false
    ) {
        guard enabled, sessionID != nil else { return }
        let now = Date.now
        guard force || lastSampleAt.map({ now.timeIntervalSince($0) >= 30 }) ?? true else { return }
        resources.refresh()
        samples.append(Sample(
            capturedAt: now,
            recordedDuration: recordedDuration,
            batteryLevel: resources.batteryLevel,
            isOnExternalPower: resources.isOnExternalPower,
            thermalState: resources.thermalState.benchmarkName,
            freeStorage: resources.freeStorage,
            lowPowerModeEnabled: resources.lowPowerModeEnabled,
            isOnWiFi: resources.isOnWiFi,
            processResidentMemoryBytes: resources.processResidentMemoryBytes,
            processCPUPercent: resources.processCPUPercent,
            audioRoute: route
        ))
        lastSampleAt = now
        persistCheckpoint()
    }

    func recordInterruption(_ value: String, route: AudioRoute = .unavailable) {
        guard enabled, sessionID != nil else { return }
        interruptions.append("\(Date.now.ISO8601Format()) \(value)")
        recordEvent("interruption: \(value)", route: route)
        persistCheckpoint()
    }

    func recordEvent(_ name: String, route: AudioRoute = .unavailable) {
        guard enabled, sessionID != nil else { return }
        events.append(Event(occurredAt: .now, name: name, route: route))
        persistCheckpoint()
    }

    @discardableResult
    func finish(
        recordingURL: URL,
        duration: TimeInterval,
        resources: ResourceMonitor,
        route: AudioRoute = .unavailable
    ) throws -> URL? {
        guard enabled, let sessionID, let startedAt, let capture else { return nil }
        record(recordedDuration: duration, resources: resources, route: route, force: true)
        recordEvent("recordingStopped", route: route)
        let endedAt = Date.now
        let values = try recordingURL.resourceValues(forKeys: [.fileSizeKey])
        let audio = AudioSummary(
            fileName: recordingURL.lastPathComponent,
            duration: duration,
            fileSizeBytes: Int64(values.fileSize ?? 0)
        )
        let metrics = Self.metrics(
            for: samples,
            events: events,
            duration: duration,
            observationEndedAt: endedAt
        )
        let report = Report(
            schemaVersion: 8,
            sessionID: sessionID,
            startedAt: startedAt,
            endedAt: endedAt,
            scenario: scenario,
            environment: Self.runtimeEnvironment(),
            capture: capture,
            audio: audio,
            initialRoute: events.first?.route ?? .unavailable,
            finalRoute: route,
            samples: samples,
            interruptions: interruptions,
            events: events,
            metrics: metrics,
            assessment: Self.assessment(for: scenario, audio: audio, samples: samples, metrics: metrics)
        )
        let url = try persist(report)
        removeCheckpoint()
        reset()
        return url
    }

    func discard() {
        // Uma falha durante o benchmark também é evidência do Gate A. O
        // checkpoint já gravado fica disponível para diagnóstico local.
        reset()
    }

    private func reset() {
        sessionID = nil
        startedAt = nil
        capture = nil
        samples = []
        interruptions = []
        events = []
        lastSampleAt = nil
        checkpointURL = nil
    }

    private func persist(_ report: Report) throws -> URL {
        let root = try reportsDirectory()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = root.appendingPathComponent("capture-\(report.sessionID.uuidString).json")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(report).write(to: url, options: .atomic)
        return url
    }

    private func persistCheckpoint() {
        guard enabled,
              let sessionID,
              let startedAt,
              let capture else { return }
        do {
            let root = try reportsDirectory()
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let url = checkpointURL ?? root.appendingPathComponent("capture-in-progress-\(sessionID.uuidString).json")
            let checkpoint = Checkpoint(
                schemaVersion: 1,
                sessionID: sessionID,
                startedAt: startedAt,
                capture: capture,
                initialRoute: events.first?.route ?? .unavailable,
                samples: samples,
                interruptions: interruptions,
                events: events
            )
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(checkpoint).write(to: url, options: .atomic)
            checkpointURL = url
        } catch {
            // Diagnóstico não pode interferir em uma sessão de áudio.
        }
    }

    private func removeCheckpoint() {
        guard let checkpointURL else { return }
        try? FileManager.default.removeItem(at: checkpointURL)
    }

    private func reportsDirectory() throws -> URL {
        if let outputDirectory { return outputDirectory }
        return try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        ).appendingPathComponent("CaptureBenchmarks", isDirectory: true)
    }

    nonisolated static func metrics(
        for samples: [Sample],
        events: [Event],
        duration: TimeInterval,
        observationEndedAt: Date? = nil
    ) -> Metrics {
        let validBatteryLevels = samples.map(\.batteryLevel).filter { $0 >= 0 }
        let batteryStart = validBatteryLevels.first
        let batteryEnd = validBatteryLevels.last
        let hours = duration / 3_600
        let batteryDeltaPerHour: Float?
        if let batteryStart, let batteryEnd, hours > 0 {
            batteryDeltaPerHour = (batteryStart - batteryEnd) / Float(hours)
        } else {
            batteryDeltaPerHour = nil
        }

        let cpuValues = samples.map(\.processCPUPercent)
        let memoryValues = samples.map(\.processResidentMemoryBytes)
        let names = Set(events.map(\.name))
        let backgroundEvidence = backgroundIntervals(
            in: events,
            observationEndedAt: observationEndedAt
        )

        return Metrics(
            batteryStart: batteryStart,
            batteryEnd: batteryEnd,
            batteryDeltaPerHour: batteryDeltaPerHour,
            highestThermalState: samples
                .map(\.thermalState)
                .max(by: { thermalRank($0) < thermalRank($1) }) ?? "unknown",
            averageProcessCPUPercent: cpuValues.isEmpty ? 0 : cpuValues.reduce(0, +) / Double(cpuValues.count),
            peakProcessCPUPercent: cpuValues.max() ?? 0,
            averageResidentMemoryBytes: memoryValues.isEmpty ? 0 : memoryValues.reduce(0, +) / Int64(memoryValues.count),
            peakResidentMemoryBytes: memoryValues.max() ?? 0,
            enteredBackground: names.contains("enteredBackground"),
            returnedToForeground: names.contains("returnedToForeground"),
            totalBackgroundDuration: backgroundEvidence.durations.reduce(0, +),
            longestBackgroundDuration: backgroundEvidence.durations.max() ?? 0,
            endedWhileInBackground: backgroundEvidence.endedWhileInBackground,
            interruptionCount: events.filter { $0.name.hasPrefix("interruption:") }.count,
            routeChangeCount: events.filter { $0.name.hasPrefix("routeChanged:") }.count
        )
    }

    nonisolated static func assessment(
        for scenario: Scenario,
        audio: AudioSummary,
        samples: [Sample],
        metrics: Metrics
    ) -> Assessment {
        guard scenario != .adHoc else {
            return Assessment(outcome: .captured, unmetCriteria: [])
        }

        var unmetCriteria: [String] = []
        if audio.fileSizeBytes <= 0 { unmetCriteria.append("Nenhum áudio foi finalizado.") }
        if samples.count < 2 { unmetCriteria.append("Faltam amostras de início e fim da captura.") }
        if !samples.map(\.recordedDuration).isNondecreasing {
            unmetCriteria.append("A duração da captura não foi monotônica.")
        }
        if let minimumDuration = scenario.minimumDuration,
           audio.duration + 2 < minimumDuration {
            unmetCriteria.append("A duração final ficou abaixo do cenário planejado.")
        }
        if scenario.requiresBackgroundRoundTrip,
           (!metrics.enteredBackground || (!metrics.returnedToForeground && !metrics.endedWhileInBackground)) {
            unmetCriteria.append("O cenário exige entrada no segundo plano e retorno ou encerramento seguro.")
        }
        if scenario.requiresBackgroundRoundTrip,
           let minimumDuration = scenario.minimumDuration,
           metrics.longestBackgroundDuration + 120 < minimumDuration {
            unmetCriteria.append("A tela bloqueada não permaneceu ativa pelo tempo exigido do cenário.")
        }
        if metrics.highestThermalState == "critical" {
            unmetCriteria.append("O aparelho atingiu estado térmico crítico.")
        }

        return Assessment(
            outcome: unmetCriteria.isEmpty ? .passed : .incomplete,
            unmetCriteria: unmetCriteria
        )
    }

    @MainActor private static func runtimeEnvironment() -> RuntimeEnvironment {
        let bundle = Bundle.main
        return RuntimeEnvironment(
            deviceModelIdentifier: hardwareIdentifier(),
            operatingSystem: "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)",
            appVersion: bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown",
            appBuild: bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
        )
    }

    nonisolated private static func thermalRank(_ name: String) -> Int {
        switch name {
        case "nominal": 0
        case "fair": 1
        case "serious": 2
        case "critical": 3
        default: -1
        }
    }

    /// Pareia os eventos do ciclo de vida. Se a captura for encerrada pela
    /// Atividade Ao Vivo ainda bloqueada, o instante final fecha o intervalo.
    nonisolated private static func backgroundIntervals(
        in events: [Event],
        observationEndedAt: Date?
    ) -> (durations: [TimeInterval], endedWhileInBackground: Bool) {
        var enteredAt: Date?
        var intervals: [TimeInterval] = []
        for event in events.sorted(by: { $0.occurredAt < $1.occurredAt }) {
            if event.name == "enteredBackground", enteredAt == nil {
                enteredAt = event.occurredAt
            } else if event.name == "returnedToForeground", let start = enteredAt {
                intervals.append(max(0, event.occurredAt.timeIntervalSince(start)))
                enteredAt = nil
            }
        }
        if let start = enteredAt, let observationEndedAt {
            intervals.append(max(0, observationEndedAt.timeIntervalSince(start)))
            return (intervals, true)
        }
        return (intervals, false)
    }

    nonisolated private static func hardwareIdentifier() -> String {
        var systemInfo = utsname()
        uname(&systemInfo)
        return withUnsafePointer(to: &systemInfo.machine) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: 1) { String(cString: $0) }
        }
    }
}

private extension Array where Element == TimeInterval {
    nonisolated var isNondecreasing: Bool {
        zip(self, dropFirst()).allSatisfy { $0 <= $1 }
    }
}

private extension ProcessInfo.ThermalState {
    var benchmarkName: String {
        switch self {
        case .nominal: "nominal"
        case .fair: "fair"
        case .serious: "serious"
        case .critical: "critical"
        @unknown default: "unknown"
        }
    }
}
