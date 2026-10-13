import Foundation
import SwiftData

nonisolated enum TranscriptionPipelineVersion {
    static let current = "3"
}

nonisolated enum ProcessingJobResumePolicy {
    static let maximumAutomaticResumes = 3

    static func shouldAutomaticallyResume(
        state: JobState,
        errorIsRetryable: Bool,
        pipelineVersion: String?,
        automaticResumeAttempts: Int
    ) -> Bool {
        if state == .queued || state == .waitingForManual || state == .waitingForResources {
            return true
        }
        guard state == .failed,
              automaticResumeAttempts < maximumAutomaticResumes else {
            return false
        }
        return errorIsRetryable || pipelineVersion != TranscriptionPipelineVersion.current
    }
}

@MainActor
final class TranscriptionWorkerGate {
    private(set) var isRunning = false

    func acquire() -> Bool {
        guard !isRunning else { return false }
        isRunning = true
        return true
    }

    func release() {
        isRunning = false
    }
}

@MainActor
@Observable
final class ProcessingCoordinator {
    enum TranscriptionState: Equatable {
        case idle, deferred(ProcessingDeferralReason), transcribing, completed, failed(String)
    }

    private(set) var transcriptionState: TranscriptionState = .idle
    private(set) var transcriptionProgress: Double = 0
    private(set) var transcriptionProgressLabel = ""
    private(set) var pendingWorkRevision = 0
    private var activeRecordingIDs: Set<UUID> = []
    private let workerGate = TranscriptionWorkerGate()

    private func hasUsableTranscript(for recording: Recording) -> Bool {
        recording.transcripts.contains {
            TranscriptionQualityPolicy.isUsable(
                text: $0.text,
                segmentCount: $0.segments.count,
                audioDuration: recording.duration
            )
        }
    }

    private func enqueue(recording: Recording, in modelContext: ModelContext, profile: ProcessingProfile, preference: ProcessingPreference) {
        let job = ProcessingJob(recording: recording, profile: profile, shouldPreferMac: preference == .preferMac)
        modelContext.insert(job)
        try? modelContext.save()
    }

    func enqueueAfterRecordingIsSaved(
        recording: Recording,
        in modelContext: ModelContext,
        profile: ProcessingProfile,
        preference: ProcessingPreference
    ) {
        guard !hasUsableTranscript(for: recording),
              recording.processingJobs.isEmpty else { return }
        enqueue(
            recording: recording,
            in: modelContext,
            profile: profile,
            preference: preference
        )
        pendingWorkRevision += 1
    }

    /// A coordenação entre dispositivos será adicionada depois. Por enquanto,
    /// esta transição preserva a regra de domínio: após 30 minutos sem Mac,
    /// o trabalho fica disponível para processamento local no iPhone.
    func refreshFallbacks(for recording: Recording, in modelContext: ModelContext, now: Date = .now) {
        var didChange = false
        for job in recording.processingJobs where job.state == .waitingForMac {
            if let fallbackAfter = job.fallbackAfter, fallbackAfter <= now {
                job.stateRaw = JobState.queued.rawValue
                didChange = true
            }
        }
        if didChange { try? modelContext.save() }
    }

    /// O fluxo padrão é sequencial e local: salvar uma gravação inicia sua
    /// transcrição. A preferência por Mac continua representada no domínio,
    /// mas só deixa um job aguardando quando o usuário a escolhe explicitamente.
    func startAfterRecordingIsSaved(
        recording: Recording,
        in modelContext: ModelContext,
        profile: ProcessingProfile,
        preference: ProcessingPreference,
        policy: ProcessingPolicyConfiguration,
        resources: ProcessingResourceSnapshot,
        locale: Locale?
    ) async {
        guard !hasUsableTranscript(for: recording) else { return }
        enqueueAfterRecordingIsSaved(
            recording: recording,
            in: modelContext,
            profile: profile,
            preference: preference
        )
        if preference == .preferMac {
            return
        }

        await runPendingWork(
            recordings: [recording],
            in: modelContext,
            policy: policy,
            resources: resources,
            locale: locale
        )
    }

    func runPendingWork(
        recordings: [Recording],
        in modelContext: ModelContext,
        policy: ProcessingPolicyConfiguration,
        resources: ProcessingResourceSnapshot,
        locale: Locale?
    ) async {
        guard workerGate.acquire() else { return }
        defer { workerGate.release() }

        for recording in recordings.sorted(by: { $0.createdAt < $1.createdAt }) {
            await processQueuedLocalWorkIfNeeded(
                for: recording,
                in: modelContext,
                policy: policy,
                resources: resources,
                locale: locale
            )
        }
    }

    /// Retoma jobs locais que já existiam antes da transição para o fluxo
    /// automático. Isso inclui a gravação preparada manualmente em versões
    /// anteriores do MVP.
    func processQueuedLocalWorkIfNeeded(
        for recording: Recording,
        in modelContext: ModelContext,
        policy: ProcessingPolicyConfiguration,
        resources: ProcessingResourceSnapshot,
        locale: Locale?
    ) async {
        // Um processo não sobrevive ao encerramento do app. Ao reabrir, um
        // job que ficou marcado como processing volta à fila em vez de deixar
        // a reunião presa em um estado que não possui worker ativo.
        var recoveredStaleJob = false
        for job in recording.processingJobs where job.state == .processing && !activeRecordingIDs.contains(recording.id) {
            job.stateRaw = JobState.queued.rawValue
            job.completedAt = nil
            recoveredStaleJob = true
        }
        if recoveredStaleJob { try? modelContext.save() }
        guard !activeRecordingIDs.contains(recording.id),
              !hasUsableTranscript(for: recording),
              let job = recording.processingJobs.first(where: { job in
                  ProcessingJobResumePolicy.shouldAutomaticallyResume(
                      state: job.state,
                      errorIsRetryable: job.lastErrorRetryable ?? false,
                      pipelineVersion: job.pipelineVersion,
                      automaticResumeAttempts: job.automaticResumeAttempts ?? 0
                  )
              }) else { return }

        switch ProcessingPolicyEngine.automaticReadiness(configuration: policy, resources: resources) {
        case .ready:
            if job.state == .failed {
                job.automaticResumeAttempts = (job.automaticResumeAttempts ?? 0) + 1
            }
            job.stateRaw = JobState.queued.rawValue
            job.deferralReasonRaw = nil
            await transcribe(recording: recording, in: modelContext, profile: job.profile, locale: locale)
        case .deferred(let reason):
            update(job: job, for: reason)
            try? modelContext.save()
            transcriptionState = .deferred(reason)
            transcriptionProgress = 0
            transcriptionProgressLabel = reason.userMessage
        }
    }

    /// Caminho explícito da UI. Ele não depende da agenda configurada nem do
    /// limite opcional de bateria, mas ainda respeita proteções do sistema.
    func processNow(
        recording: Recording,
        in modelContext: ModelContext,
        profile: ProcessingProfile,
        resources: ProcessingResourceSnapshot,
        locale: Locale?
    ) async {
        guard !hasUsableTranscript(for: recording) else { return }
        recording.processingJobs
            .filter { $0.state == .failed }
            .forEach {
                $0.automaticResumeAttempts = 0
                $0.lastErrorRetryable = true
            }
        switch ProcessingPolicyEngine.manualReadiness(resources: resources) {
        case .ready:
            await transcribe(recording: recording, in: modelContext, profile: profile, locale: locale)
        case .deferred(let reason):
            deferInitialProcessing(
                recording: recording,
                in: modelContext,
                profile: profile,
                reason: reason
            )
        }
    }

    /// Versões anteriores do MVP já podem ter uma transcrição local concluída
    /// sem um `ProcessingResult`. Criar o snapshot é seguro: ele não relê nem
    /// altera o arquivo de áudio original e impede que a evolução do domínio
    /// apague o histórico já produzido no aparelho.
    func restoreInitialResultIfNeeded(for recording: Recording, in modelContext: ModelContext) {
        guard !recording.processingJobs.flatMap(\.results).contains(where: { $0.kind == .initial }),
              let transcript = recording.transcripts.max(by: { $0.createdAt < $1.createdAt }),
              TranscriptionQualityPolicy.isUsable(
                text: transcript.text,
                segmentCount: transcript.segments.count,
                audioDuration: recording.duration
              ) else {
            return
        }

        let job = recording.processingJobs.max(by: { $0.createdAt < $1.createdAt }) ?? ProcessingJob(
            recording: recording,
            profile: .balanced,
            shouldPreferMac: false
        )
        if job.modelContext == nil {
            modelContext.insert(job)
        }
        job.stateRaw = JobState.completed.rawValue
        job.startedAt = job.startedAt ?? transcript.createdAt
        job.completedAt = job.completedAt ?? transcript.createdAt

        persistInitialResult(
            for: transcript,
            in: recording,
            job: job,
            profile: job.profile,
            modelContext: modelContext
        )
        try? modelContext.save()
    }

    /// Descarta somente derivados que não passaram pela validação de qualidade.
    /// O M4A original, seus metadados, participantes e notas nunca entram nesta
    /// limpeza. Ela permite reiniciar uma transcrição ruim sem misturar jobs ou
    /// resultados de uma tentativa anterior com a nova execução.
    @discardableResult
    func discardIncompleteDerivedData(for recording: Recording, in modelContext: ModelContext) -> Bool {
        guard !recording.transcripts.isEmpty, !hasUsableTranscript(for: recording) else { return false }

        let jobs = Array(recording.processingJobs)
        let transcripts = Array(recording.transcripts)
        let analyses = Array(recording.analyses)

        recording.activeResultID = nil
        recording.detectedLanguageIdentifier = nil
        recording.processingJobs.removeAll()
        recording.transcripts.removeAll()
        recording.analyses.removeAll()

        for job in jobs { modelContext.delete(job) }
        for transcript in transcripts { modelContext.delete(transcript) }
        for analysis in analyses { modelContext.delete(analysis) }

        activeRecordingIDs.remove(recording.id)
        transcriptionState = .idle
        transcriptionProgress = 0
        transcriptionProgressLabel = ""
        try? modelContext.save()
        return true
    }

    /// Cria uma nova versão de Transcript para preservar reprocessamentos futuros.
    /// A execução acontece somente depois de a captura ter sido finalizada.
    func transcribe(recording: Recording, in modelContext: ModelContext, profile: ProcessingProfile = .balanced, locale: Locale? = nil) async {
        guard transcriptionState != .transcribing,
              activeRecordingIDs.insert(recording.id).inserted else { return }
        defer { activeRecordingIDs.remove(recording.id) }
        guard !hasUsableTranscript(for: recording) else { return }
        guard recording.hasOriginalAudio else {
            transcriptionState = .failed("O áudio original não está disponível neste aparelho.")
            return
        }

        transcriptionState = .transcribing
        transcriptionProgress = 0
        transcriptionProgressLabel = "Preparando processamento local"
        let job = recording.processingJobs.first(where: {
            $0.state == .queued || $0.state == .waitingForManual || $0.state == .waitingForResources || $0.state == .processing || $0.state == .failed
        })
            ?? ProcessingJob(recording: recording, profile: profile, shouldPreferMac: false)
        job.profileRaw = profile.rawValue
        job.pipelineVersion = TranscriptionPipelineVersion.current
        job.stateRaw = JobState.processing.rawValue
        job.deferralReasonRaw = nil
        job.startedAt = .now
        job.completedAt = nil
        job.lastErrorMessage = nil
        job.lastErrorRetryable = nil
        if job.modelContext == nil { modelContext.insert(job) }
        try? modelContext.save()

        do {
            let checkpoint = job.transcriptionCheckpointData.flatMap {
                try? JSONDecoder().decode(TranscriptionCheckpoint.self, from: $0)
            }
            if let checkpoint {
                let completed = checkpoint.chunks.filter(\.isCompleted).count
                transcriptionProgress = Double(completed) / Double(max(1, checkpoint.chunks.count))
                if completed < checkpoint.chunks.count {
                    transcriptionProgressLabel = "Retomando no trecho \(completed + 1) de \(checkpoint.chunks.count)"
                }
            }
            let draft = try await AppleSpeechTranscriptionProvider().transcribe(
                audio: AudioAssetDescriptor(
                    url: recording.originalAudioURL,
                    duration: recording.duration,
                    format: recording.audioAsset?.format ?? "m4a"
                ),
                locale: locale,
                checkpoint: checkpoint,
                progress: { [weak self] value, label in
                    guard let self else { return }
                    self.transcriptionProgress = max(self.transcriptionProgress, value)
                    self.transcriptionProgressLabel = label
                    TranscriptionBackgroundTaskManager.shared.updateProgress(
                        recordingID: recording.id,
                        fraction: value,
                        label: label
                    )
                },
                checkpointUpdated: { checkpoint in
                    job.transcriptionCheckpointData = try JSONEncoder().encode(checkpoint)
                    try modelContext.save()
                }
            )

            let transcript = Transcript(
                languageIdentifier: draft.languageIdentifier,
                engine: draft.engine,
                engineVersion: draft.engineVersion,
                text: draft.text
            )
            transcript.recording = recording
            recording.transcripts.append(transcript)
            for draftSegment in draft.segments {
                let segment = TranscriptSegment(
                    startTime: draftSegment.startTime,
                    endTime: draftSegment.endTime,
                    text: draftSegment.text,
                    speakerID: draftSegment.speakerID,
                    confidence: draftSegment.confidence
                )
                segment.transcript = transcript
                transcript.segments.append(segment)
                modelContext.insert(segment)
            }
            modelContext.insert(transcript)
            recording.detectedLanguageIdentifier = draft.languageIdentifier
            job.stateRaw = JobState.completed.rawValue
            job.completedAt = .now
            job.transcriptionCheckpointData = nil
            job.lastErrorMessage = nil
            job.lastErrorRetryable = nil
            job.automaticResumeAttempts = 0
            persistInitialResult(
                for: transcript,
                in: recording,
                job: job,
                profile: profile,
                modelContext: modelContext
            )
            try modelContext.save()
            transcriptionState = .completed
            transcriptionProgress = 1
            transcriptionProgressLabel = "Transcrição concluída"
        } catch is CancellationError {
            job.stateRaw = JobState.queued.rawValue
            job.completedAt = nil
            try? modelContext.save()
            transcriptionState = .idle
            transcriptionProgress = 0
            transcriptionProgressLabel = "Processamento pausado; o progresso foi salvo"
        } catch {
            let message = TranscriptionErrorMapper.userMessage(for: error)
            job.stateRaw = JobState.failed.rawValue
            job.completedAt = .now
            job.lastErrorMessage = message
            job.lastErrorRetryable = TranscriptionErrorMapper.isRetryable(error)
            if let transcriptionError = error as? TranscriptionError,
               case .insufficientContent = transcriptionError {
                // Reutilizar um checkpoint completo reproduziria para sempre o
                // mesmo resultado insuficiente. Uma tentativa manual deve
                // reconhecer os trechos novamente, preservando sempre o áudio.
                job.transcriptionCheckpointData = nil
            }
            try? modelContext.save()
            transcriptionState = .failed(message)
            transcriptionProgress = 0
            transcriptionProgressLabel = ""
        }
    }

    /// Mantém uma cópia imutável do resultado produzido por esta execução.
    /// Um refinamento futuro no Mac criará outro `ProcessingResult`, deixando
    /// este primeiro resultado disponível para comparação e recuperação.
    private func persistInitialResult(
        for transcript: Transcript,
        in recording: Recording,
        job: ProcessingJob,
        profile: ProcessingProfile,
        modelContext: ModelContext
    ) {
        let result = ProcessingResult(
            kind: .initial,
            transcript: transcript.text,
            profile: profile
        )
        result.pipelineVersion = job.pipelineVersion
        result.transcriptionEngineVersion = "\(transcript.engine) \(transcript.engineVersion)"
        result.sourceTranscriptID = transcript.id
        result.job = job
        job.results.append(result)
        recording.activeResultID = result.id
        modelContext.insert(result)
    }

    private func deferInitialProcessing(
        recording: Recording,
        in modelContext: ModelContext,
        profile: ProcessingProfile,
        reason: ProcessingDeferralReason
    ) {
        let job = recording.processingJobs.first(where: {
            $0.state == .queued || $0.state == .waitingForManual || $0.state == .waitingForResources || $0.state == .failed
        }) ?? ProcessingJob(recording: recording, profile: profile, shouldPreferMac: false)
        job.profileRaw = profile.rawValue
        update(job: job, for: reason)
        if job.modelContext == nil { modelContext.insert(job) }
        try? modelContext.save()
        transcriptionState = .deferred(reason)
        transcriptionProgress = 0
        transcriptionProgressLabel = reason.userMessage
    }

    private func update(job: ProcessingJob, for reason: ProcessingDeferralReason) {
        job.deferralReasonRaw = reason.rawValue
        job.stateRaw = reason == .manualSchedule
            ? JobState.waitingForManual.rawValue
            : JobState.waitingForResources.rawValue
    }
}
