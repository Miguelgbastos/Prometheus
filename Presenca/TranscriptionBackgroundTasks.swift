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

/// Ponte não isolada entre a fila privada do `BGTaskScheduler` e o domínio da
/// aplicação. O scheduler chama este ponto fora da Main Actor; somente a
/// tarefa curta que encaminha a execução faz o hop explícito para a UI.
///
/// Não registrar closures criadas dentro de `TranscriptionBackgroundTaskManager`
/// aqui: como o manager é `@MainActor`, essas closures herdam o isolamento e o
/// runtime do Swift 6 encerra o processo antes de seu corpo ser executado.
nonisolated private enum BackgroundTaskLaunchBridge {
    static func automatic(_ task: BGTask) {
        let taskBox = BackgroundTaskBox(task)
        Task { @MainActor in
            TranscriptionBackgroundTaskManager.shared.receiveBackgroundLaunch(
                task: taskBox.task,
                recordingID: nil,
                userInitiated: false
            )
        }
    }
}

nonisolated enum BackgroundTranscriptionPolicy {
    static let processingIdentifier = "com.miguelbastos.prometheus.transcription.processing"
    static let continuedPrefix = "com.miguelbastos.prometheus.transcription.continued"
    static let continuedWildcard = "\(continuedPrefix).*"
    /// O callback de tarefas contínuas dinâmicas apresentou um crash de
    /// isolamento no iOS 27. Enquanto ele não for certificado fisicamente,
    /// ações iniciadas pelo usuário usam o processamento local em primeiro
    /// plano; tarefas automáticas continuam usando o identificador estável.
    static let continuedProcessingEnabled = false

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
    private var pendingLaunches: [(BGTask, UUID?, Bool)] = []
    private var automaticRequestPending = false
    private var automaticRegistered = false

    init() {}

    func registerAutomaticHandler() {
        guard !automaticRegistered else { return }
        let processingRegistered = BGTaskScheduler.shared.register(
            forTaskWithIdentifier: BackgroundTranscriptionPolicy.processingIdentifier,
            using: nil,
            launchHandler: BackgroundTaskLaunchBridge.automatic
        )
        automaticRegistered = processingRegistered
    }

    func configure(
        modelContainer: ModelContainer,
        coordinator: ProcessingCoordinator
    ) {
        let monitor = ResourceMonitor()
        configure { [weak self, modelContainer] recordingID, userInitiated in
            // O handler pode sobreviver à reconstrução de App/Scene. Reter
            // apenas mainContext deixa seu container ser liberado no iOS.
            let context = modelContainer.mainContext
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

    /// A captura sempre vence uma tarefa derivada. Cancelamos somente a
    /// solicitação automática ainda pendente; um job já em execução também
    /// encontra o diário de captura e se encerra sem iniciar transcrição.
    func suspendAutomaticProcessingForActiveCapture() {
        BGTaskScheduler.shared.cancel(
            taskRequestWithIdentifier: BackgroundTranscriptionPolicy.processingIdentifier
        )
        automaticRequestPending = false
    }

    func submitUserInitiated(recordingID: UUID) async -> Bool {
        guard BackgroundTranscriptionPolicy.continuedProcessingEnabled else {
            return false
        }
        guard RecordingPriorityPolicy.allowsProcessing(
            activeCapture: RecordingRecoveryManager.hasActiveCapture
        ) else {
            return false
        }
        // Mantém o fallback explícito para processamento em primeiro plano
        // até que a API de tarefas contínuas dinâmicas seja recertificada.
        _ = recordingID
        return false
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
        // O progresso permanece no estado do job e na interface do app.
        // Não atualizamos uma `BGContinuedProcessingTask` enquanto essa API
        // estiver desabilitada por segurança.
        _ = (recordingID, fraction, label)
    }

    fileprivate func receiveBackgroundLaunch(task: BGTask, recordingID: UUID?, userInitiated: Bool) {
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

        let operation = Task { @MainActor [weak self] in
            let success = await handler(recordingID, userInitiated)
            task.setTaskCompleted(success: success)
            self?.runningTasks[identifier] = nil
        }
        runningTasks[identifier] = operation
        task.expirationHandler = {
            operation.cancel()
        }
    }
}
