import Foundation
import SwiftData

nonisolated enum TranscriptionPipelineVersion {
    static let current = "7"
    static let restoredLibrary = "restored-library-v1"
}

/// Limite do job inteiro, complementar ao limite de cada trecho do
/// reconhecedor. Ele evita que uma preparação de assets ou uma etapa opcional
/// de falantes deixe a reunião em "Processando" indefinidamente.
nonisolated enum ProcessingJobWatchdogPolicy {
    static let minimum: TimeInterval = 5 * 60
    static let maximum: TimeInterval = 20 * 60

    static func timeout(forAudioDuration duration: TimeInterval) -> TimeInterval {
        let sanitizedDuration = duration.isFinite ? max(0, duration) : 0
        return min(maximum, max(minimum, sanitizedDuration))
    }

    static func hasExpired(
        lastActivityAt: Date,
        audioDuration: TimeInterval,
        now: Date = .now
    ) -> Bool {
        now.timeIntervalSince(lastActivityAt) >= timeout(forAudioDuration: audioDuration)
    }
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
        // Uma recuperação de backup não é autorização para inferência nova,
        // mesmo depois de atualizarmos a versão do pipeline. Processar agora
        // passa por transcribe(), que troca este marcador pela versão atual.
        if pipelineVersion == TranscriptionPipelineVersion.restoredLibrary { return false }
        guard state == .failed,
              automaticResumeAttempts < maximumAutomaticResumes else {
            return false
        }
        return errorIsRetryable || pipelineVersion != TranscriptionPipelineVersion.current
    }
}

nonisolated enum ProcessingJobRecoveryPolicy {
    static let interruptedMessage = "O processamento foi interrompido. O progresso salvo será retomado quando possível."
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
private final class TranscriptionCallbackSink {
    weak var coordinator: ProcessingCoordinator?
    let job: ProcessingJob
    let recordingID: UUID
    let generation: UUID
    let modelContext: ModelContext

    init(
        coordinator: ProcessingCoordinator,
        job: ProcessingJob,
        recording: Recording,
        modelContext: ModelContext
    ) {
        self.coordinator = coordinator
        self.job = job
        recordingID = recording.id
        generation = coordinator.progressGeneration
        self.modelContext = modelContext
    }

    private var ownsFeedback: Bool {
        coordinator?.acceptsFeedback(recordingID: recordingID, generation: generation) == true
    }

    func transcriptionProgress(_ value: Double, label: String) {
        guard ownsFeedback else { return }
        job.lastActivityAt = .now
        coordinator?.applyTranscriptionProgress(
            value,
            label: label,
            recordingID: recordingID
        )
    }

    func processingStage(_ stage: ProcessingStepProgress.Stage) {
        guard ownsFeedback else { return }
        coordinator?.applyProcessingStage(stage, recordingID: recordingID)
    }

    func persistTranscriptionCheckpoint(
        _ checkpoint: TranscriptionCheckpoint
    ) throws {
        guard ownsFeedback else { throw CancellationError() }
        job.lastActivityAt = .now
        job.transcriptionCheckpointData = try JSONEncoder().encode(checkpoint)
        try modelContext.save()
        coordinator?.updateLiveTranscript(
            from: checkpoint,
            recordingID: recordingID
        )
    }

    func liveResult(_ partial: RecognizedAudioChunk) {
        guard ownsFeedback else { return }
        coordinator?.applyLiveResult(partial, recordingID: recordingID)
    }

    func diarizationProgress(_ value: Double, label: String) {
        guard ownsFeedback else { return }
        job.lastActivityAt = .now
        coordinator?.applyDiarizationProgress(
            value,
            label: label,
            recordingID: recordingID
        )
    }

    func rediarizationProgress(_ value: Double, label: String) {
        guard ownsFeedback else { return }
        job.lastActivityAt = .now
        coordinator?.applyRediarizationProgress(value, label: label)
    }

    func persistDiarizationCheckpoint(
        _ checkpoint: DiarizationCheckpoint
    ) throws {
        guard ownsFeedback else { throw CancellationError() }
        job.lastActivityAt = .now
        job.diarizationCheckpointData = try JSONEncoder().encode(checkpoint)
        try modelContext.save()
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
    private(set) var stepProgress = ProcessingStepProgress()
    private(set) var pendingWorkRevision = 0
    private(set) var liveRecordingID: UUID?
    private(set) var liveTranscriptText = ""
    private(set) var liveTranscriptSegments: [TranscriptSegmentDraft] = []
    private var activeRecordingIDs: Set<UUID> = []
    fileprivate var progressGeneration = UUID()
    fileprivate func acceptsFeedback(recordingID: UUID, generation: UUID) -> Bool {
        ProcessingFeedbackPolicy.accepts(recordingID: recordingID, generation: generation,
            liveRecordingID: liveRecordingID, currentGeneration: progressGeneration,
            isActive: isProcessingRecording(recordingID) && transcriptionState == .transcribing)
    }
    func isProcessingRecording(_ id: UUID) -> Bool { activeRecordingIDs.contains(id) }
    private var activeDiarizationBenchmark: DiarizationBenchmarkCollector?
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

    /// Prazo rígido também aplicado pelo trabalhador do Mac. O polling em
    /// primeiro plano verifica esse prazo; não promete despertar app fechado.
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
        // Uma versão do Mac escolhida explicitamente já atende à leitura.
        // Reabrir o app não inicia outra inferência nem invalida essa escolha.
        guard !MeetingVersionSelection.resolve(recording).isMac else { return }
        // Um processo não sobrevive ao encerramento do app. Ao reabrir,
        // registramos a interrupção como uma falha recuperável, em vez de
        // simplesmente recolocar o job na fila. Assim ela respeita o mesmo
        // limite de tentativas automáticas das demais falhas e não entra em
        // ciclo infinito caso uma etapa volte a travar a cada inicialização.
        var recoveredStaleJob = false
        for job in recording.processingJobs where job.state == .processing && !activeRecordingIDs.contains(recording.id) {
            job.stateRaw = JobState.failed.rawValue
            job.completedAt = .now
            job.lastErrorMessage = ProcessingJobRecoveryPolicy.interruptedMessage
            job.lastErrorRetryable = true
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
                let wasRetryable = $0.lastErrorRetryable ?? false
                var checkpoint = $0.transcriptionCheckpointData.flatMap {
                    try? JSONDecoder().decode(TranscriptionCheckpoint.self, from: $0)
                }
                let resetPendingChunks = checkpoint?.resetIncompleteChunksForManualRetry() ?? false
                $0.automaticResumeAttempts = 0
                $0.lastErrorRetryable = true
                if resetPendingChunks, let checkpoint {
                    $0.transcriptionCheckpointData = try? JSONEncoder().encode(checkpoint)
                } else if !wasRetryable {
                    $0.transcriptionCheckpointData = nil
                }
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

    func rediarize(
        recording: Recording,
        in modelContext: ModelContext
    ) async {
        guard (try? RecordingDeletionJournal.markerExists(recording.id)) == false,
              transcriptionState != .transcribing,
              activeRecordingIDs.insert(recording.id).inserted,
              recording.hasOriginalAudio,
              let transcript = recording.transcripts.max(by: {
                  $0.createdAt < $1.createdAt
              }) else { return }
        defer { activeRecordingIDs.remove(recording.id) }

        transcriptionState = .transcribing
        transcriptionProgress = 0
        transcriptionProgressLabel = "Reagrupando falantes"
        progressGeneration = UUID()
        stepProgress = .init(stage: .speakers)
        liveRecordingID = recording.id
        let job = recording.processingJobs.max {
            $0.createdAt < $1.createdAt
        } ?? ProcessingJob(
            recording: recording,
            profile: .balanced,
            shouldPreferMac: false
        )
        if job.modelContext == nil { modelContext.insert(job) }
        let callbackSink = TranscriptionCallbackSink(
            coordinator: self,
            job: job,
            recording: recording,
            modelContext: modelContext
        )
        let checkpoint = job.diarizationCheckpointData.flatMap {
            try? JSONDecoder().decode(DiarizationCheckpoint.self, from: $0)
        }
        let diarizationStartedAt = Date.now
        let benchmark = DiarizationBenchmarkCollector()
        activeDiarizationBenchmark = benchmark
        let resourceSampler = Task { @MainActor [weak benchmark] in
            while !Task.isCancelled {
                try? await Task.sleep(
                    for: DiarizationBenchmarkReporter.resourceSamplingInterval
                )
                guard !Task.isCancelled else { return }
                benchmark?.sample()
            }
        }
        defer {
            resourceSampler.cancel()
            if activeDiarizationBenchmark === benchmark {
                activeDiarizationBenchmark = nil
            }
        }
        let diarizationProvider = FluidAudioDiarizationProvider()
        do {
            let diarization = try await diarizationProvider.diarize(
                audio: AudioAssetDescriptor(
                    url: recording.originalAudioURL,
                    duration: recording.duration,
                    format: recording.audioAsset?.format ?? "m4a"
                ),
                expectedSpeakerCount: recording.expectedSpeakerCount,
                progress: { value, label in
                    await callbackSink.rediarizationProgress(value, label: label)
                },
                checkpoint: checkpoint,
                windowCompleted: { checkpoint in
                    try await callbackSink.persistDiarizationCheckpoint(checkpoint)
                }
            )
            persistDiarizationBenchmark(
                outcome: .completed,
                recording: recording,
                job: job,
                profile: job.profile,
                diarization: diarization,
                provider: diarizationProvider.descriptor,
                collector: benchmark,
                startedAt: diarizationStartedAt,
                failureDiagnostic: nil
            )
            let orderedSegments = transcript.segments.sorted {
                $0.startTime < $1.startTime
            }
            let drafts = orderedSegments.map {
                TranscriptSegmentDraft(
                    startTime: $0.startTime,
                    endTime: $0.endTime,
                    text: $0.text,
                    speakerID: nil,
                    confidence: $0.confidence
                )
            }
            let aligned = SpeakerTurnAligner.assign(
                transcriptSegments: drafts,
                diarizationSegments: diarization.segments
            )
            // A nova inferência pode alterar clusters e índices. Preservar
            // primeiro as correções/nomes anteriores, sem atribuí-los por ordem.
            // Se o snapshot não puder ser salvo, nada abaixo é modificado.
            let snapshot = DiarizationReviewSnapshot(id: UUID(), recordingID: recording.id,
                transcriptID: transcript.id, createdAt: .now, previousAlgorithmVersion: checkpoint?.version,
                speakers: recording.speakers.map {
                    .init(id: $0.id, displayName: $0.displayName, localLabel: $0.localLabel, manuallyAdjusted: $0.manuallyAdjusted)
                }, assignments: orderedSegments.map {
                    .init(segmentID: $0.id, speakerID: $0.speakerID, startTime: $0.startTime, endTime: $0.endTime)
                })
            _ = try DiarizationReviewHistory.persist(snapshot)
            for (segment, assignment) in zip(orderedSegments, aligned) {
                segment.speakerID = assignment.speakerID
            }

            let oldSpeakers = recording.speakers
            recording.speakers.removeAll()
            oldSpeakers.forEach { modelContext.delete($0) }
            persistDetectedSpeakers(
                from: diarization,
                in: recording,
                modelContext: modelContext
            )
            try modelContext.save()
            transcriptionState = .completed
            transcriptionProgress = 1
            transcriptionProgressLabel = "Falantes atualizados; confira os nomes."
        } catch is CancellationError {
            persistDiarizationBenchmark(
                outcome: .cancelled,
                recording: recording,
                job: job,
                profile: job.profile,
                diarization: nil,
                provider: diarizationProvider.descriptor,
                collector: benchmark,
                startedAt: diarizationStartedAt,
                failureDiagnostic: nil
            )
            transcriptionState = .idle
            transcriptionProgressLabel = "Diarização pausada"
        } catch OnDeviceDiarizationError.modelsUnavailable {
            persistDiarizationBenchmark(
                outcome: .failed,
                recording: recording,
                job: job,
                profile: job.profile,
                diarization: nil,
                provider: diarizationProvider.descriptor,
                collector: benchmark,
                startedAt: diarizationStartedAt,
                failureDiagnostic: .modelsUnavailable
            )
            transcriptionState = .failed(
                TranscriptionError.diarizationModelsUnavailable.localizedDescription
            )
            transcriptionProgressLabel = ""
        } catch {
            persistDiarizationBenchmark(
                outcome: .failed,
                recording: recording,
                job: job,
                profile: job.profile,
                diarization: nil,
                provider: diarizationProvider.descriptor,
                collector: benchmark,
                startedAt: diarizationStartedAt,
                failureDiagnostic: .classify(error)
            )
            transcriptionState = .failed(
                TranscriptionError.diarizationFailed.localizedDescription
            )
            transcriptionProgressLabel = ""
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
            includesDiarization: !recording.speakers.isEmpty,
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
        // Resultados recebidos são versões preservadas, não lixo de uma
        // tentativa do iPhone. Apagar a origem quebraria seu vínculo/seleção.
        guard !recording.processingJobs.flatMap(\.results).contains(where: { $0.macTranscriptionData != nil }) else { return false }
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
        liveRecordingID = nil
        liveTranscriptText = ""
        liveTranscriptSegments = []
        try? modelContext.save()
        return true
    }

    /// Cria uma nova versão de Transcript para preservar reprocessamentos futuros.
    /// A execução acontece somente depois de a captura ter sido finalizada.
    func transcribe(recording: Recording, in modelContext: ModelContext, profile: ProcessingProfile = .balanced, locale: Locale? = nil) async {
        guard (try? RecordingDeletionJournal.markerExists(recording.id)) == false,
              transcriptionState != .transcribing,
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
        progressGeneration = UUID()
        stepProgress = .init()
        liveRecordingID = recording.id
        liveTranscriptText = ""
        liveTranscriptSegments = []
        let benchmarkStartedAt = Date.now
        let requestedLanguageIdentifier = locale?.identifier(.bcp47)
        let job = recording.processingJobs.first(where: {
            $0.state == .queued || $0.state == .waitingForManual || $0.state == .waitingForResources || $0.state == .processing || $0.state == .failed
        })
            ?? ProcessingJob(recording: recording, profile: profile, shouldPreferMac: false)
        job.profileRaw = profile.rawValue
        job.pipelineVersion = TranscriptionPipelineVersion.current
        job.stateRaw = JobState.processing.rawValue
        job.deferralReasonRaw = nil
        job.startedAt = .now
        job.lastActivityAt = .now
        job.completedAt = nil
        job.lastErrorMessage = nil
        job.lastErrorRetryable = nil
        if job.modelContext == nil { modelContext.insert(job) }
        try? modelContext.save()
        let watchdogTask = Task { @MainActor [weak self, weak job] in
            // O cronômetro é deliberadamente menor que o prazo de inatividade.
            // Assim, uma reunião longa pode continuar além de vinte minutos
            // enquanto produz checkpoints ou atualizações reais de progresso,
            // mas um provider parado ainda é recuperado automaticamente.
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(30))
                } catch {
                    return
                }
                guard let self, let job, job.state == .processing else { return }
                self.expireProcessingJobIfNeeded(
                    job,
                    recording: recording,
                    in: modelContext
                )
            }
        }
        defer { watchdogTask.cancel() }
        let callbackSink = TranscriptionCallbackSink(
            coordinator: self,
            job: job,
            recording: recording,
            modelContext: modelContext
        )

        do {
            let checkpoint = job.transcriptionCheckpointData.flatMap {
                try? JSONDecoder().decode(TranscriptionCheckpoint.self, from: $0)
            }
            if let checkpoint {
                updateLiveTranscript(from: checkpoint, recordingID: recording.id)
                let completed = checkpoint.chunks.filter(\.isCompleted).count
                transcriptionProgress = Double(completed) / Double(max(1, checkpoint.chunks.count))
                stepProgress = .init(stage: .transcription, fraction: transcriptionProgress)
                if completed < checkpoint.chunks.count {
                    transcriptionProgressLabel = "Retomando no trecho \(completed + 1) de \(checkpoint.chunks.count)"
                }
            }
            var draft = try await AppleSpeechTranscriptionProvider().transcribe(
                audio: AudioAssetDescriptor(
                    url: recording.originalAudioURL,
                    duration: recording.duration,
                    format: recording.audioAsset?.format ?? "m4a"
                ),
                locale: locale,
                checkpoint: checkpoint,
                progress: { value, label in
                    await callbackSink.transcriptionProgress(value, label: label)
                },
                checkpointUpdated: { checkpoint in
                    try await callbackSink.persistTranscriptionCheckpoint(
                        checkpoint
                    )
                },
                liveResult: { partial in
                    await callbackSink.liveResult(partial)
                },
                stageUpdated: { stage in
                    await callbackSink.processingStage(stage)
                }
            )
            guard job.state == .processing else {
                throw TranscriptionError.timedOut
            }

            let savedDiarization = job.diarizationCheckpointData.flatMap {
                try? JSONDecoder().decode(DiarizationCheckpoint.self, from: $0)
            }
            let diarization: DiarizationDraft?
            var diarizationNotice: String?
            if ProcessingProfilePolicy.runsAutomaticDiarization(for: profile) {
                let diarizationStartedAt = Date.now
                let benchmark = DiarizationBenchmarkCollector()
                activeDiarizationBenchmark = benchmark
                let resourceSampler = Task { @MainActor [weak benchmark] in
                    while !Task.isCancelled {
                        try? await Task.sleep(
                            for: DiarizationBenchmarkReporter.resourceSamplingInterval
                        )
                        guard !Task.isCancelled else { return }
                        benchmark?.sample()
                    }
                }
                let diarizationProvider = FluidAudioDiarizationProvider()
                defer {
                    resourceSampler.cancel()
                    if activeDiarizationBenchmark === benchmark {
                        activeDiarizationBenchmark = nil
                    }
                }
                do {
                    diarization = try await diarizationProvider.diarize(
                        audio: AudioAssetDescriptor(
                            url: recording.originalAudioURL,
                            duration: recording.duration,
                            format: recording.audioAsset?.format ?? "m4a"
                        ),
                        expectedSpeakerCount: recording.expectedSpeakerCount,
                        progress: { value, label in
                            await callbackSink.diarizationProgress(value, label: label)
                        },
                        checkpoint: savedDiarization,
                        windowCompleted: { checkpoint in
                            try await callbackSink.persistDiarizationCheckpoint(
                                checkpoint
                            )
                        }
                    )
                    persistDiarizationBenchmark(
                        outcome: .completed,
                        recording: recording,
                        job: job,
                        profile: profile,
                        diarization: diarization,
                        provider: diarizationProvider.descriptor,
                        collector: benchmark,
                        startedAt: diarizationStartedAt,
                        failureDiagnostic: nil
                    )
                } catch is CancellationError {
                    persistDiarizationBenchmark(
                        outcome: .cancelled,
                        recording: recording,
                        job: job,
                        profile: profile,
                        diarization: nil,
                        provider: diarizationProvider.descriptor,
                        collector: benchmark,
                        startedAt: diarizationStartedAt,
                        failureDiagnostic: nil
                    )
                    throw CancellationError()
                } catch {
                    persistDiarizationBenchmark(
                        outcome: .failed,
                        recording: recording,
                        job: job,
                        profile: profile,
                        diarization: nil,
                        provider: diarizationProvider.descriptor,
                        collector: benchmark,
                        startedAt: diarizationStartedAt,
                        failureDiagnostic: .classify(error)
                    )
                    guard DiarizationFallbackPolicy.shouldCompleteTranscript(after: error) else {
                        throw error
                    }
                    diarization = nil
                    diarizationNotice = DiarizationFallbackPolicy.completionNotice(for: error)
                }
            } else {
                diarization = nil
                diarizationNotice = "Transcrição concluída; a identificação de falantes pode ser executada depois."
            }
            guard job.state == .processing else {
                throw TranscriptionError.timedOut
            }
            if let diarization {
                draft = TranscriptDraft(
                    languageIdentifier: draft.languageIdentifier,
                    engine: draft.engine,
                    engineVersion: draft.engineVersion,
                    text: draft.text,
                    segments: SpeakerTurnAligner.assign(
                        transcriptSegments: draft.segments,
                        diarizationSegments: diarization.segments
                    )
                )
            }
            liveTranscriptText = draft.text
            liveTranscriptSegments = draft.segments
            if let diarization {
                persistDetectedSpeakers(
                    from: diarization,
                    in: recording,
                    modelContext: modelContext
                )
            }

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
                includesDiarization: diarization != nil,
                modelContext: modelContext
            )
            try modelContext.save()
            transcriptionState = .completed
            transcriptionProgress = 1
            transcriptionProgressLabel = diarizationNotice ?? "Transcrição concluída"
            // A atividade contínua do sistema precisa receber a conclusão
            // explícita. Sem isso, uma diarização opcional indisponível podia
            // deixar a Live Activity em 75% apesar de a transcrição estar salva.
            TranscriptionBackgroundTaskManager.shared.updateProgress(
                recordingID: recording.id,
                fraction: 1,
                label: transcriptionProgressLabel
            )
            persistTranscriptionBenchmark(
                outcome: .completed,
                recording: recording,
                job: job,
                profile: profile,
                requestedLanguageIdentifier: requestedLanguageIdentifier,
                resolvedLanguageIdentifier: draft.languageIdentifier,
                transcriptSegmentCount: draft.segments.count,
                diarizationCompleted: diarization != nil,
                transcriptionEngine: draft.engine,
                failureDiagnostic: nil,
                startedAt: benchmarkStartedAt,
                completedChunkCount: TranscriptionChunkingPolicy.default.chunks(for: recording.duration).count
            )
        } catch is CancellationError {
            job.stateRaw = JobState.queued.rawValue
            job.completedAt = nil
            try? modelContext.save()
            transcriptionState = .idle
            transcriptionProgress = 0
            transcriptionProgressLabel = "Processamento pausado; o progresso foi salvo"
            persistTranscriptionBenchmark(
                outcome: .cancelled,
                recording: recording,
                job: job,
                profile: profile,
                requestedLanguageIdentifier: requestedLanguageIdentifier,
                resolvedLanguageIdentifier: nil,
                transcriptSegmentCount: 0,
                diarizationCompleted: false,
                transcriptionEngine: nil,
                failureDiagnostic: nil,
                startedAt: benchmarkStartedAt
            )
        } catch {
            let message = TranscriptionErrorMapper.userMessage(for: error)
            job.stateRaw = JobState.failed.rawValue
            job.completedAt = .now
            job.lastErrorMessage = message
            job.lastErrorRetryable = TranscriptionErrorMapper.isRetryable(error)
            try? modelContext.save()
            transcriptionState = .failed(message)
            transcriptionProgress = 0
            transcriptionProgressLabel = ""
            persistTranscriptionBenchmark(
                outcome: .failed,
                recording: recording,
                job: job,
                profile: profile,
                requestedLanguageIdentifier: requestedLanguageIdentifier,
                resolvedLanguageIdentifier: nil,
                transcriptSegmentCount: 0,
                diarizationCompleted: false,
                transcriptionEngine: nil,
                failureDiagnostic: TranscriptionErrorMapper.diagnostic(for: error),
                startedAt: benchmarkStartedAt
            )
        }
    }

    /// Persiste métricas de validação para o roadmap sem associá-las à reunião
    /// ou ao conteúdo privado dela. Uma falha ao gravar o diagnóstico nunca
    /// altera o estado do job nem a transcrição que já foi preservada.
    private func persistTranscriptionBenchmark(
        outcome: TranscriptionBenchmarkReporter.Outcome,
        recording: Recording,
        job: ProcessingJob,
        profile: ProcessingProfile,
        requestedLanguageIdentifier: String?,
        resolvedLanguageIdentifier: String?,
        transcriptSegmentCount: Int,
        diarizationCompleted: Bool,
        transcriptionEngine: String?,
        failureDiagnostic: TranscriptionFailureDiagnostic?,
        startedAt: Date,
        completedChunkCount: Int? = nil
    ) {
        let expectedChunkCount = TranscriptionChunkingPolicy.default.chunks(
            for: recording.duration
        ).count
        let persistedChunkCount = job.transcriptionCheckpointData
            .flatMap { try? JSONDecoder().decode(TranscriptionCheckpoint.self, from: $0) }?
            .chunks
            .filter(\.isCompleted)
            .count ?? 0
        let report = TranscriptionBenchmarkReporter.Report(
            outcome: outcome,
            requestedLanguageIdentifier: requestedLanguageIdentifier,
            resolvedLanguageIdentifier: resolvedLanguageIdentifier,
            profile: profile,
            audioDurationSeconds: recording.duration,
            elapsedProcessingSeconds: Date.now.timeIntervalSince(startedAt),
            expectedChunkCount: expectedChunkCount,
            completedChunkCount: completedChunkCount ?? persistedChunkCount,
            transcriptSegmentCount: transcriptSegmentCount,
            diarizationCompleted: diarizationCompleted,
            transcriptionEngine: transcriptionEngine,
            failureDiagnostic: failureDiagnostic
        )
        _ = try? TranscriptionBenchmarkReporter.persist(report)
    }

    /// Métricas de validação do Gate B. O diagnóstico é um artefato técnico
    /// local e não leva conteúdo da reunião, nomes, caminhos ou embeddings.
    private func persistDiarizationBenchmark(
        outcome: DiarizationBenchmarkReporter.Outcome,
        recording: Recording,
        job: ProcessingJob,
        profile: ProcessingProfile,
        diarization: DiarizationDraft?,
        provider: DiarizationProviderDescriptor,
        collector: DiarizationBenchmarkCollector,
        startedAt: Date,
        failureDiagnostic: DiarizationBenchmarkReporter.FailureDiagnostic?
    ) {
        let expectedWindowCount = DiarizationWindowingPolicy.chunks(
            for: recording.duration
        ).count
        let checkpoint = job.diarizationCheckpointData
            .flatMap { try? JSONDecoder().decode(DiarizationCheckpoint.self, from: $0) }
        let completedWindowCount = checkpoint?.windows.count ?? 0
        let detectedSpeakerCount = Set(diarization?.segments.map(\.speakerID) ?? []).count
        let scenario = DiarizationBenchmarkReporter.Scenario.fromLaunchArguments()
        let benchmarkReference = scenario.flatMap { _ in
            DiarizationBenchmarkReporter.Scenario.referenceSpeakerCount()
        }
        let report = DiarizationBenchmarkReporter.Report(
            outcome: outcome,
            profile: profile,
            diarizationProvider: provider,
            scenario: scenario,
            audioDurationSeconds: recording.duration,
            elapsedProcessingSeconds: Date.now.timeIntervalSince(startedAt),
            expectedWindowCount: expectedWindowCount,
            completedWindowCount: completedWindowCount,
            expectedSpeakerCount: benchmarkReference ?? recording.expectedSpeakerCount,
            detectedSpeakerCount: detectedSpeakerCount,
            continuity: .from(checkpoint: checkpoint),
            resources: collector.metrics(),
            failureDiagnostic: failureDiagnostic
        )
        _ = try? DiarizationBenchmarkReporter.persist(report)
    }

    private func expireProcessingJobIfNeeded(
        _ job: ProcessingJob,
        recording: Recording,
        in modelContext: ModelContext
    ) {
        guard job.state == .processing,
              let lastActivityAt = job.lastActivityAt ?? job.startedAt,
              ProcessingJobWatchdogPolicy.hasExpired(
                  lastActivityAt: lastActivityAt,
                  audioDuration: recording.duration
              ) else { return }
        let message = TranscriptionError.timedOut.localizedDescription
        job.stateRaw = JobState.failed.rawValue
        job.completedAt = .now
        job.lastErrorMessage = message
        job.lastErrorRetryable = true
        try? modelContext.save()
        guard liveRecordingID == recording.id else { return }
        transcriptionState = .failed(message)
        transcriptionProgressLabel = ""
    }

    fileprivate func applyProcessingStage(_ stage: ProcessingStepProgress.Stage, recordingID: UUID) {
        guard liveRecordingID == recordingID, isProcessingRecording(recordingID) else { return }
        stepProgress = .init(stage: stage)
    }

    fileprivate func applyTranscriptionProgress(
        _ value: Double,
        label: String,
        recordingID: UUID
    ) {
        let pipelineProgress = value * 0.75
        stepProgress = stepProgress.speechProgress(value)
        transcriptionProgress = max(transcriptionProgress, pipelineProgress)
        transcriptionProgressLabel = label
        TranscriptionBackgroundTaskManager.shared.updateProgress(
            recordingID: recordingID,
            fraction: pipelineProgress,
            label: label
        )
    }

    fileprivate func applyDiarizationProgress(
        _ value: Double,
        label: String,
        recordingID: UUID
    ) {
        activeDiarizationBenchmark?.sample()
        let pipelineProgress = 0.75 + (value * 0.25)
        stepProgress = .init(stage: .speakers)
        transcriptionProgress = max(transcriptionProgress, pipelineProgress)
        transcriptionProgressLabel = label
        TranscriptionBackgroundTaskManager.shared.updateProgress(
            recordingID: recordingID,
            fraction: pipelineProgress,
            label: label
        )
    }

    fileprivate func applyRediarizationProgress(
        _ value: Double,
        label: String
    ) {
        stepProgress = .init(stage: .speakers)
        transcriptionProgress = max(transcriptionProgress, value)
        transcriptionProgressLabel = label
    }

    fileprivate func applyLiveResult(
        _ partial: RecognizedAudioChunk,
        recordingID: UUID
    ) {
        liveRecordingID = recordingID
        liveTranscriptText = partial.text
        liveTranscriptSegments = partial.segments
    }

    fileprivate func updateLiveTranscript(
        from checkpoint: TranscriptionCheckpoint,
        recordingID: UUID
    ) {
        let merged = TranscriptChunkMerger.merge(
            checkpoint.chunks.compactMap(\.result),
            audioDuration: checkpoint.audioDuration
        )
        liveRecordingID = recordingID
        liveTranscriptText = merged.text
        liveTranscriptSegments = merged.segments
    }

    private func persistDetectedSpeakers(
        from diarization: DiarizationDraft,
        in recording: Recording,
        modelContext: ModelContext
    ) {
        let orderedIDs = diarization.segments
            .sorted { $0.startTime < $1.startTime }
            .reduce(into: [UUID]()) { result, segment in
                if !result.contains(segment.speakerID) {
                    result.append(segment.speakerID)
                }
            }
        for (index, id) in orderedIDs.enumerated()
        where !recording.speakers.contains(where: { $0.id == id }) {
            let speaker = Speaker(id: id, localLabel: "Falante \(index + 1)")
            speaker.recording = recording
            recording.speakers.append(speaker)
            modelContext.insert(speaker)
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
        includesDiarization: Bool,
        modelContext: ModelContext
    ) {
        let result = ProcessingResult(
            kind: .initial,
            transcript: transcript.text,
            profile: profile
        )
        result.pipelineVersion = job.pipelineVersion
        result.transcriptionEngineVersion = "\(transcript.engine) \(transcript.engineVersion)"
        if includesDiarization {
            result.diarizationEngineVersion = "FluidAudio 0.15.6 • offline pyannote/WeSpeaker/VBx"
        }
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
