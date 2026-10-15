import BackgroundTasks
import Foundation
import SwiftData

/// `BGTask` é criado e entregue exclusivamente pelo scheduler na fila dele.
/// O app só o toca depois de encaminhá-lo integralmente à Main Actor, onde
/// define expiração e conclusão. A caixa torna essa transferência explícita
/// para o verificador de concorrência do Swift 6.
nonisolated private final class BackgroundTaskBox: @unchecked Sendable {
    let task: BGTask

    init(_ task: BGTask) {
        self.task = task
    }
}

nonisolated enum BackgroundTranscriptionPolicy {
    static let processingIdentifier = "com.miguelbastos.presenca.mvp.transcription.processing"
    static let continuedPrefix = "com.miguelbastos.presenca.mvp.transcription.continued"
    static let continuedWildcard = "\(continuedPrefix).*"

    struct AutomaticRequestRequirements: Equatable, Sendable {
        let requiresExternalPower: Bool
        let requiresNetworkConnectivity: Bool
    }

    /// A solicitação ao sistema deve refletir a agenda escolhida. A
    /// transcrição é local, portanto a agenda automática nunca exige rede;
    /// Wi-Fi só é uma condição quando o próprio usuário a seleciona.
    static func automaticRequirements(
        for schedule: ProcessingSchedule
    ) -> AutomaticRequestRequirements {
        switch schedule {
        case .automatic:
            AutomaticRequestRequirements(
                requiresExternalPower: false,
                requiresNetworkConnectivity: false
            )
        case .whenCharging:
            AutomaticRequestRequirements(
                requiresExternalPower: true,
                requiresNetworkConnectivity: false
            )
        case .wifiAndCharging:
            AutomaticRequestRequirements(
                requiresExternalPower: true,
                requiresNetworkConnectivity: true
            )
        case .manual:
            AutomaticRequestRequirements(
                requiresExternalPower: false,
                requiresNetworkConnectivity: false
            )
        }
    }

    static func continuedIdentifier(recordingID: UUID) -> String {
        "\(continuedPrefix).\(recordingID.uuidString)"
    }
}

@MainActor
final class TranscriptionBackgroundTaskManager {
    static let shared = TranscriptionBackgroundTaskManager()

    typealias Handler = @MainActor @Sendable (_ recordingID: UUID?, _ userInitiated: Bool) async -> Bool

    private var handler: Handler?
    private var runningTasks: [String: Task<Void, Never>] = [:]
    private var continuedTasks: [UUID: BGContinuedProcessingTask] = [:]
    private var pendingLaunches: [(BGTask, UUID?, Bool)] = []
    private var automaticRequestPending = false
    private var automaticRegistered = false
    /// Tarefas contínuas usam IDs dinâmicos. Cada ID precisa de seu próprio
    /// handler antes de ser submetido; registrar somente o curinga do plist
    /// permite a declaração do identificador, mas não o torna executável.
    private var continuedRegisteredIdentifiers = Set<String>()

    private init() {}

    func registerAutomaticHandler() {
        guard !automaticRegistered else { return }
        let processingRegistered = BGTaskScheduler.shared.register(
            forTaskWithIdentifier: BackgroundTranscriptionPolicy.processingIdentifier,
            using: nil
        ) { task in
            Self.forwardLaunch(task: task, recordingID: nil, userInitiated: false)
        }
        automaticRegistered = processingRegistered
    }

    func configure(
        modelContainer: ModelContainer,
        coordinator: ProcessingCoordinator
    ) {
        let context = modelContainer.mainContext
        let monitor = ResourceMonitor()
        configure { [weak self] recordingID, userInitiated in
            // Não iniciamos trabalho derivado enquanto existe uma captura
            // local. Isso também protege um launch de BGTask de competir com
            // a sessão de áudio que o usuário ainda está gravando.
            guard RecordingPriorityPolicy.allowsProcessing(
                activeCapture: RecordingRecoveryManager.hasActiveCapture
            ) else {
                return false
            }
            let descriptor = FetchDescriptor<Recording>()
            guard let recordings = try? context.fetch(descriptor) else { return false }
            monitor.refresh()
            let defaults = UserDefaults.standard
            let localeIdentifier = defaults.string(forKey: "transcriptionLocale") ?? "pt-BR"
            let locale = localeIdentifier == "automatic"
                ? nil
                : Locale(identifier: localeIdentifier)

            if userInitiated, let recordingID,
               let recording = recordings.first(where: { $0.id == recordingID }) {
                let profile = ProcessingProfile(
                    rawValue: defaults.string(forKey: "processingProfile") ?? ""
                ) ?? .balanced
                await coordinator.processNow(
                    recording: recording,
                    in: context,
                    profile: profile,
                    resources: monitor.processingSnapshot,
                    locale: locale
                )
                let schedule = ProcessingSchedule(
                    rawValue: defaults.string(forKey: "processingSchedule") ?? ""
                ) ?? .automatic
                if !recording.processingJobs.contains(where: { $0.state == .completed }),
                   (recording.processingJobs.last?.lastErrorRetryable ?? false),
                   schedule != .manual {
                    self?.scheduleAutomaticProcessing(for: schedule)
                }
                return !Task.isCancelled
                    && recording.processingJobs.contains { $0.state == .completed }
            }

            let schedule = ProcessingSchedule(
                rawValue: defaults.string(forKey: "processingSchedule") ?? ""
            ) ?? .automatic
            await coordinator.runPendingWork(
                recordings: recordings,
                in: context,
                policy: ProcessingPolicyConfiguration(
                    schedule: schedule,
                    deferBelowTwentyPercent: defaults.object(
                        forKey: "deferBelowTwentyPercent"
                    ) as? Bool ?? true
                ),
                resources: monitor.processingSnapshot,
                locale: locale
            )
            let hasRemainingWork = recordings.contains { recording in
                recording.processingJobs.contains { job in
                    ProcessingJobResumePolicy.shouldAutomaticallyResume(
                        state: job.state,
                        errorIsRetryable: job.lastErrorRetryable ?? false,
                        pipelineVersion: job.pipelineVersion,
                        automaticResumeAttempts: job.automaticResumeAttempts ?? 0
                    )
                }
            }
            if hasRemainingWork && schedule != .manual {
                self?.scheduleAutomaticProcessing(for: schedule)
            }
            return !Task.isCancelled
        }
    }

    func configure(handler: @escaping Handler) {
        self.handler = handler
        let launches = pendingLaunches
        pendingLaunches.removeAll()
        for launch in launches {
            start(task: launch.0, recordingID: launch.1, userInitiated: launch.2)
        }
    }

    func scheduleAutomaticProcessing(for schedule: ProcessingSchedule) {
        guard automaticRegistered,
              !automaticRequestPending,
              RecordingPriorityPolicy.allowsProcessing(
                activeCapture: RecordingRecoveryManager.hasActiveCapture
              ) else { return }
        let request = BGProcessingTaskRequest(
            identifier: BackgroundTranscriptionPolicy.processingIdentifier
        )
        let requirements = BackgroundTranscriptionPolicy.automaticRequirements(for: schedule)
        request.requiresExternalPower = requirements.requiresExternalPower
        request.requiresNetworkConnectivity = requirements.requiresNetworkConnectivity
        request.earliestBeginDate = Date(timeIntervalSinceNow: 60)
        automaticRequestPending = true

        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.submit(request)
            } catch {
                self.automaticRequestPending = false
            }
        }
    }

    func submitUserInitiated(recordingID: UUID) async -> Bool {
        guard RecordingPriorityPolicy.allowsProcessing(
            activeCapture: RecordingRecoveryManager.hasActiveCapture
        ) else {
            return false
        }
        let identifier = BackgroundTranscriptionPolicy.continuedIdentifier(recordingID: recordingID)
        guard registerContinuedHandler(for: recordingID, identifier: identifier) else {
            return false
        }
        let request = BGContinuedProcessingTaskRequest(
            identifier: identifier,
            title: "Transcrevendo reunião",
            subtitle: "Processamento local no iPhone"
        )
        request.strategy = .fail
        do {
            try await submit(request)
            return true
        } catch {
            return false
        }
    }

    /// Ao contrário das tarefas de processamento agendadas, registrations de
    /// `BGContinuedProcessingTask` podem ocorrer após o launch. Fazemos isso
    /// imediatamente antes da submissão, usando o ID concreto da reunião.
    /// Assim, uma rejeição do sistema volta como `false` e a UI processa em
    /// primeiro plano, em vez de disparar a exceção fatal do scheduler.
    private func registerContinuedHandler(for recordingID: UUID, identifier: String) -> Bool {
        guard !continuedRegisteredIdentifiers.contains(identifier) else { return true }
        let registered = BGTaskScheduler.shared.register(
            forTaskWithIdentifier: identifier,
            using: nil
        ) { task in
            Self.forwardLaunch(task: task, recordingID: recordingID, userInitiated: true)
        }
        guard registered else { return false }
        continuedRegisteredIdentifiers.insert(identifier)
        return true
    }

    /// O scheduler invoca seu handler numa fila própria. Não capturamos `self`
    /// (isolado à Main Actor) nessa closure; isso evita a precondição de
    /// isolamento do Swift 6 antes que o hop assíncrono possa acontecer.
    nonisolated private static func forwardLaunch(
        task: BGTask,
        recordingID: UUID?,
        userInitiated: Bool
    ) {
        let taskBox = BackgroundTaskBox(task)
        Task { @MainActor in
            Self.shared.receive(
                task: taskBox.task,
                recordingID: recordingID,
                userInitiated: userInitiated
            )
        }
    }

    private func submit(_ request: BGTaskRequest) async throws {
        if #available(iOS 27.0, *) {
            try await BGTaskScheduler.shared.submitTaskRequest(request)
        } else {
            try BGTaskScheduler.shared.submit(request)
        }
    }

    func updateProgress(
        recordingID: UUID,
        fraction: Double,
        label: String
    ) {
        guard let task = continuedTasks[recordingID] else { return }
        task.progress.totalUnitCount = 1_000
        task.progress.completedUnitCount = max(
            task.progress.completedUnitCount,
            Int64(min(1, max(0, fraction)) * 1_000)
        )
        task.updateTitle("Transcrevendo reunião", subtitle: label)
    }

    private func receive(task: BGTask, recordingID: UUID?, userInitiated: Bool) {
        automaticRequestPending = false
        guard handler != nil else {
            task.expirationHandler = { [weak self] in
                Task { @MainActor in
                    self?.pendingLaunches.removeAll {
                        $0.0.identifier == task.identifier
                    }
                    task.setTaskCompleted(success: false)
                }
            }
            pendingLaunches.append((task, recordingID, userInitiated))
            return
        }
        start(task: task, recordingID: recordingID, userInitiated: userInitiated)
    }

    private func start(task: BGTask, recordingID: UUID?, userInitiated: Bool) {
        guard let handler else {
            task.setTaskCompleted(success: false)
            return
        }
        let identifier = task.identifier
        if let continued = task as? BGContinuedProcessingTask, let recordingID {
            continued.progress.totalUnitCount = 1_000
            continued.progress.completedUnitCount = 0
            continuedTasks[recordingID] = continued
        }

        let operation = Task { @MainActor [weak self] in
            let success = await handler(recordingID, userInitiated)
            task.setTaskCompleted(success: success)
            self?.runningTasks[identifier] = nil
            if let recordingID {
                self?.continuedTasks[recordingID] = nil
            }
        }
        runningTasks[identifier] = operation
        task.expirationHandler = {
            operation.cancel()
        }
    }
}
