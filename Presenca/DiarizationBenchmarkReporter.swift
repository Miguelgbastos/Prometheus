import Foundation

/// Evidência técnica local para o Gate B. O relatório não contém texto,
/// nomes, identificadores da reunião, caminhos de arquivos nem embeddings.
nonisolated enum DiarizationBenchmarkReporter {
    static let schemaVersion = 3
    static let maximumStoredReports = 100
    /// A coleta é deliberadamente esparsa: mede picos de uma execução longa
    /// sem competir com a diarização ou manter dados de áudio em memória.
    static let resourceSamplingInterval: Duration = .seconds(5)

    enum Scenario: String, Codable, Sendable, CaseIterable {
        case fiveMinutes = "5m"
        case thirtyMinutes = "30m"
        case sixtyMinutes = "60m"
        case oneTwentyMinutes = "120m"

        var plannedDuration: TimeInterval {
            switch self {
            case .fiveMinutes: 5 * 60
            case .thirtyMinutes: 30 * 60
            case .sixtyMinutes: 60 * 60
            case .oneTwentyMinutes: 120 * 60
            }
        }

        /// Uma margem proporcional absorve o momento exato de parar sem
        /// declarar como cenário completo uma sessão materialmente curta.
        var toleratedShortfall: TimeInterval {
            min(120, plannedDuration * 0.1)
        }

        static func fromLaunchArguments(
            _ arguments: [String] = ProcessInfo.processInfo.arguments
        ) -> Scenario? {
            guard let flagIndex = arguments.firstIndex(of: "-diarizationBenchmarkScenario"),
                  arguments.indices.contains(flagIndex + 1) else {
                return nil
            }
            return Scenario(rawValue: arguments[flagIndex + 1])
        }

        /// Referência usada apenas para avaliar um cenário físico conhecido.
        /// Não é uma preferência de produto e nunca chega ao agrupador de
        /// falantes: o resultado continua sendo uma medição independente.
        static func referenceSpeakerCount(
            from arguments: [String] = ProcessInfo.processInfo.arguments
        ) -> Int? {
            guard let flagIndex = arguments.firstIndex(
                of: "-diarizationBenchmarkReferenceSpeakers"
            ), arguments.indices.contains(flagIndex + 1),
              let value = Int(arguments[flagIndex + 1]), value > 0 else {
                return nil
            }
            return value
        }
    }

    enum ScenarioDurationStatus: String, Codable, Sendable, Equatable {
        case completedDuration
        case incompleteDuration
    }

    enum Outcome: String, Codable, Sendable, Equatable {
        case completed
        case failed
        case cancelled
    }

    enum FailureDiagnostic: String, Codable, Sendable, Equatable {
        case noSpeech
        case modelsUnavailable
        case unavailable
        case unexpected

        static func classify(_ error: Error) -> FailureDiagnostic {
            switch error as? OnDeviceDiarizationError {
            case .noSpeech: .noSpeech
            case .modelsUnavailable: .modelsUnavailable
            case .unavailable: .unavailable
            case nil: .unexpected
            }
        }
    }

    enum ThermalState: String, Codable, Sendable, Equatable, Comparable {
        case nominal
        case fair
        case serious
        case critical

        private var rank: Int {
            switch self {
            case .nominal: 0
            case .fair: 1
            case .serious: 2
            case .critical: 3
            }
        }

        static func < (lhs: ThermalState, rhs: ThermalState) -> Bool {
            lhs.rank < rhs.rank
        }
    }

    struct ResourceMetrics: Codable, Sendable, Equatable {
        let peakResidentMemoryBytes: Int64
        let peakCPUPercent: Double
        let highestThermalState: ThermalState
        let initialBatteryLevel: Double?
        let finalBatteryLevel: Double?
    }

    /// Agregados para verificar se clusters reaparecem de uma janela para a
    /// próxima. Não armazena os IDs, embeddings ou qualquer conteúdo da fala.
    struct ContinuityMetrics: Codable, Sendable, Equatable {
        let speakerProfileCount: Int
        let adjacentWindowBoundaryCount: Int
        let boundariesWithSharedSpeakerCount: Int
        /// Contagens agregadas, uma por janela concluída. Elas permitem
        /// distinguir uma subdetecção do motor de uma fusão indevida durante
        /// a continuidade global, sem persistir IDs, embeddings ou conteúdo.
        let windowSpeakerCounts: [Int]?

        init(
            speakerProfileCount: Int,
            adjacentWindowBoundaryCount: Int,
            boundariesWithSharedSpeakerCount: Int,
            windowSpeakerCounts: [Int]? = nil
        ) {
            self.speakerProfileCount = speakerProfileCount
            self.adjacentWindowBoundaryCount = adjacentWindowBoundaryCount
            self.boundariesWithSharedSpeakerCount = boundariesWithSharedSpeakerCount
            self.windowSpeakerCounts = windowSpeakerCounts
        }

        var boundaryContinuityCoverage: Double? {
            guard adjacentWindowBoundaryCount > 0 else { return nil }
            return Double(boundariesWithSharedSpeakerCount)
                / Double(adjacentWindowBoundaryCount)
        }

        var maximumWindowSpeakerCount: Int? {
            windowSpeakerCounts?.max()
        }

        static func from(checkpoint: DiarizationCheckpoint?) -> ContinuityMetrics {
            guard let checkpoint else {
                return .init(
                    speakerProfileCount: 0,
                    adjacentWindowBoundaryCount: 0,
                    boundariesWithSharedSpeakerCount: 0,
                    windowSpeakerCounts: nil
                )
            }
            let windows = checkpoint.windows.sorted { $0.index < $1.index }
            let sharedBoundaryCount = zip(windows, windows.dropFirst()).reduce(0) {
                count,
                pair in
                let leadingSpeakers = Set(pair.0.segments.map(\.speakerID))
                let trailingSpeakers = Set(pair.1.segments.map(\.speakerID))
                return count + (leadingSpeakers.isDisjoint(with: trailingSpeakers) ? 0 : 1)
            }
            return .init(
                speakerProfileCount: checkpoint.speakerProfiles.count,
                adjacentWindowBoundaryCount: max(0, windows.count - 1),
                boundariesWithSharedSpeakerCount: sharedBoundaryCount,
                windowSpeakerCounts: windows.map { window in
                    Set(window.segments.map(\.speakerID)).count
                }
            )
        }
    }

    struct Report: Codable, Sendable, Equatable, Identifiable {
        let id: UUID
        let schemaVersion: Int
        let finishedAt: Date
        let outcome: Outcome
        let profile: String
        let diarizationProvider: DiarizationProviderDescriptor?
        let scenario: Scenario?
        let scenarioDurationStatus: ScenarioDurationStatus?
        let audioDurationSeconds: TimeInterval
        let elapsedProcessingSeconds: TimeInterval
        let expectedWindowCount: Int
        let completedWindowCount: Int
        let expectedSpeakerCount: Int?
        let detectedSpeakerCount: Int
        let continuity: ContinuityMetrics
        let resources: ResourceMetrics
        let failureDiagnostic: FailureDiagnostic?

        var coverage: Double {
            guard expectedWindowCount > 0 else { return 0 }
            return min(1, max(0, Double(completedWindowCount) / Double(expectedWindowCount)))
        }

        var realTimeFactor: Double? {
            guard audioDurationSeconds > 0, elapsedProcessingSeconds > 0 else { return nil }
            return elapsedProcessingSeconds / audioDurationSeconds
        }

        /// Disponível apenas quando a reunião foi configurada com uma
        /// quantidade esperada. Não é uma medida de DER: ela não examina nem
        /// armazena o conteúdo do áudio.
        var speakerCountDifference: Int? {
            expectedSpeakerCount.map { detectedSpeakerCount - $0 }
        }

        init(
            id: UUID = UUID(),
            finishedAt: Date = .now,
            outcome: Outcome,
            profile: ProcessingProfile,
            diarizationProvider: DiarizationProviderDescriptor? = nil,
            scenario: Scenario?,
            audioDurationSeconds: TimeInterval,
            elapsedProcessingSeconds: TimeInterval,
            expectedWindowCount: Int,
            completedWindowCount: Int,
            expectedSpeakerCount: Int?,
            detectedSpeakerCount: Int,
            continuity: ContinuityMetrics,
            resources: ResourceMetrics,
            failureDiagnostic: FailureDiagnostic?
        ) {
            let sanitizedAudioDuration = max(0, audioDurationSeconds)
            let durationStatus = scenario.map {
                sanitizedAudioDuration >= $0.plannedDuration - $0.toleratedShortfall
                    ? ScenarioDurationStatus.completedDuration
                    : .incompleteDuration
            }
            self.id = id
            self.schemaVersion = DiarizationBenchmarkReporter.schemaVersion
            self.finishedAt = finishedAt
            self.outcome = outcome
            self.profile = profile.rawValue
            self.diarizationProvider = diarizationProvider
            self.scenario = scenario
            self.audioDurationSeconds = sanitizedAudioDuration
            self.scenarioDurationStatus = durationStatus
            self.elapsedProcessingSeconds = max(0, elapsedProcessingSeconds)
            self.expectedWindowCount = max(0, expectedWindowCount)
            self.completedWindowCount = min(
                max(0, completedWindowCount),
                max(0, expectedWindowCount)
            )
            self.expectedSpeakerCount = expectedSpeakerCount.map { max(1, $0) }
            self.detectedSpeakerCount = max(0, detectedSpeakerCount)
            self.continuity = continuity
            self.resources = resources
            self.failureDiagnostic = failureDiagnostic
        }
    }

    /// Leitura local consolidada dos relatórios de diagnóstico. Ela só indica
    /// que há evidência técnica suficiente para uma revisão humana; nunca
    /// aprova o Gate B e não mede DER, sobreposição ou splits/merges.
    struct ScenarioEvidence: Sendable, Equatable, Identifiable {
        enum State: String, Sendable, Equatable {
            case notRun
            case incomplete
            case missingSpeakerReference
            case speakerCountMismatch
            case readyForTechnicalReview
        }

        let scenario: Scenario
        let state: State
        let attemptCount: Int
        let completedAttemptCount: Int
        let latestFinishedAt: Date?
        let highestThermalState: ThermalState?
        let bestBoundaryContinuityCoverage: Double?
        let latestSpeakerCountDifference: Int?

        var id: Scenario { scenario }
    }

    static func persist(_ report: Report, in directory: URL? = nil) throws -> URL {
        let destination = try directory ?? reportsDirectory()
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let filename = "attempt-\(report.finishedAt.timeIntervalSince1970)-\(report.id.uuidString).json"
        let url = destination.appendingPathComponent(filename)
        try encoded(report).write(to: url, options: .atomic)
        try trimReports(in: destination)
        return url
    }

    static func encoded(_ report: Report) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(report)
    }

    /// Lê somente relatórios do esquema atual. Arquivos corrompidos ou de um
    /// esquema anterior são ignorados para que o diagnóstico nunca afete a
    /// gravação ou o processamento da reunião.
    static func loadReports(in directory: URL? = nil) throws -> [Report] {
        let source = try directory ?? reportsDirectory()
        guard FileManager.default.fileExists(atPath: source.path) else { return [] }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let urls = try FileManager.default.contentsOfDirectory(
            at: source,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )
        return urls.compactMap { url in
            guard url.pathExtension == "json",
                  let data = try? Data(contentsOf: url),
                  let report = try? decoder.decode(Report.self, from: data),
                  report.schemaVersion == schemaVersion else {
                return nil
            }
            return report
        }
        .sorted { $0.finishedAt > $1.finishedAt }
    }

    /// Um cenário só fica pronto para revisão técnica quando houve uma
    /// execução completa, sem térmica crítica, com referência conhecida e
    /// contagem compatível. Ainda assim, não mede DER, sobreposição ou erros
    /// de split/merge: esses exigem uma avaliação humana separada.
    static func evaluateScenarioEvidence(
        reports: [Report]
    ) -> [ScenarioEvidence] {
        Scenario.allCases.map { scenario in
            let attempts = reports
                .filter { $0.scenario == scenario }
                .sorted { $0.finishedAt > $1.finishedAt }
            let completed = attempts.filter {
                $0.outcome == .completed
                    && $0.scenarioDurationStatus == .completedDuration
                    && $0.coverage == 1
                    && $0.resources.highestThermalState != .critical
            }
            let referenced = completed.filter { $0.expectedSpeakerCount != nil }
            let matchingCount = referenced.filter { $0.speakerCountDifference == 0 }
            let state: ScenarioEvidence.State
            if completed.isEmpty {
                state = attempts.isEmpty ? .notRun : .incomplete
            } else if referenced.isEmpty {
                state = .missingSpeakerReference
            } else if matchingCount.isEmpty {
                state = .speakerCountMismatch
            } else {
                state = .readyForTechnicalReview
            }
            return ScenarioEvidence(
                scenario: scenario,
                state: state,
                attemptCount: attempts.count,
                completedAttemptCount: completed.count,
                latestFinishedAt: attempts.first?.finishedAt,
                highestThermalState: attempts.map(\.resources.highestThermalState).max(),
                bestBoundaryContinuityCoverage: attempts.compactMap {
                    $0.continuity.boundaryContinuityCoverage
                }.max(),
                latestSpeakerCountDifference: referenced.first?.speakerCountDifference
            )
        }
    }

    static func reportsDirectory() throws -> URL {
        let root = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        return root
            .appendingPathComponent("TranscriptionDiagnostics", isDirectory: true)
            .appendingPathComponent("DiarizationBenchmarks", isDirectory: true)
    }

    static func trimReports(
        in directory: URL,
        maximumCount: Int = maximumStoredReports
    ) throws {
        let urls = try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        )
        let sorted = urls.sorted {
            let lhs = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            let rhs = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            return lhs > rhs
        }
        for url in sorted.dropFirst(max(0, maximumCount)) {
            try FileManager.default.removeItem(at: url)
        }
    }
}

@MainActor
final class DiarizationBenchmarkCollector {
    private let resources = ResourceMonitor()
    private let initialBatteryLevel: Double?
    private var peakResidentMemoryBytes: Int64 = 0
    private var peakCPUPercent = 0.0
    private var highestThermalState: DiarizationBenchmarkReporter.ThermalState = .nominal

    init() {
        resources.refresh()
        initialBatteryLevel = Self.normalizedBatteryLevel(resources.batteryLevel)
        sample()
    }

    func sample() {
        resources.refresh()
        peakResidentMemoryBytes = max(peakResidentMemoryBytes, resources.processResidentMemoryBytes)
        peakCPUPercent = max(peakCPUPercent, resources.processCPUPercent)
        highestThermalState = max(highestThermalState, Self.thermalState(from: resources.thermalState))
    }

    func metrics() -> DiarizationBenchmarkReporter.ResourceMetrics {
        sample()
        return .init(
            peakResidentMemoryBytes: peakResidentMemoryBytes,
            peakCPUPercent: peakCPUPercent,
            highestThermalState: highestThermalState,
            initialBatteryLevel: initialBatteryLevel,
            finalBatteryLevel: Self.normalizedBatteryLevel(resources.batteryLevel)
        )
    }

    private static func normalizedBatteryLevel(_ value: Float) -> Double? {
        value >= 0 ? Double(value) : nil
    }

    private static func thermalState(
        from state: ProcessInfo.ThermalState
    ) -> DiarizationBenchmarkReporter.ThermalState {
        switch state {
        case .nominal: .nominal
        case .fair: .fair
        case .serious: .serious
        case .critical: .critical
        @unknown default: .fair
        }
    }
}
