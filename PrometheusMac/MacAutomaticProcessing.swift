import CloudKit
import Foundation
import Observation
import IOKit.ps
import Network

nonisolated struct MacAutomaticResourceSnapshot: Equatable, Sendable {
    let externalPower: Bool
    let wifi: Bool
}

nonisolated struct MacAutomaticFeedback: Equatable, Sendable {
    let step: MacAutomaticStep
    let detail: String
    let running: Bool
    var retryAt: Date? = nil
}

nonisolated private enum MacAutomaticDeliveryError: LocalizedError {
    case notSaved
    var errorDescription: String? { "Não foi possível salvar a fila de envio neste Mac. Os resultados locais foram preservados; tente novamente." }
}

nonisolated private struct MacAutomaticFeedbackSource: Equatable {
    let audio: CloudAudioDescriptor
    let transcript: CloudTranscript?
    let request: CloudMacWorkRequest?
    init(_ envelope: CloudRecordingEnvelope) {
        audio = envelope.audio; transcript = envelope.transcript; request = envelope.macWorkRequest
    }
}

/// O snapshot de rede inicia desconhecido (false), nunca libera Wi-Fi por
/// ausência de informação. IOKit distingue tomada de bateria/UPS no Mac.
@MainActor private final class MacAutomaticResources {
    private var wifi = false
    private let monitor = NWPathMonitor()
    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let available = path.status == .satisfied && path.usesInterfaceType(.wifi)
            Task { @MainActor [weak self] in self?.wifi = available }
        }
        monitor.start(queue: DispatchQueue(label: "com.prometheus.mac.automatic-resources"))
    }
    deinit { monitor.cancel() }
    func snapshot() -> MacAutomaticResourceSnapshot {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let source = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else {
            return .init(externalPower: false, wifi: wifi)
        }
        return .init(externalPower: (source as String) == kIOPMACPowerKey, wifi: wifi)
    }
}

@MainActor private final class AutomaticRunSession {
    var lease: CloudMacWorkLease?
    var ownsTranscription = false
    var ownershipLost = false
}

/// Duas fases com claims independentes: STT até o fallback e enriquecimento
/// retomável posterior. Nunca transforma a biblioteca inteira em pedidos.
@MainActor @Observable final class MacAutomaticProcessingCoordinator {
    private(set) var activeRecordingID: UUID?
    private(set) var message = ""
    private(set) var statusRevision = 0
    private var feedback: [UUID: MacAutomaticFeedback] = [:]
    private var feedbackSources: [UUID: MacAutomaticFeedbackSource] = [:]
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private let store: CloudAutomaticProcessingStore
    @ObservationIgnored private let enrichmentStore: CloudAutomaticProcessingStore
    @ObservationIgnored private let enricher: (any MacAutomaticEnriching)?
    @ObservationIgnored private let owner: UUID
    @ObservationIgnored private let resourcesAllowWork: @MainActor () -> Bool
    @ObservationIgnored private let acceptsWork: @MainActor () -> Bool
    @ObservationIgnored private let scheduleResources: @MainActor () -> MacAutomaticResourceSnapshot
    @ObservationIgnored private var retryAfter: [UUID: Date] = [:]
    @ObservationIgnored private var initialDone = Set<UUID>()
    @ObservationIgnored private var enrichmentDone = Set<UUID>()
    @ObservationIgnored private var localDone = Set<UUID>()
    // Uma leitura por áudio na sessão, inclusive quando não existe checkpoint.
    // Não exige abrir a reunião nem relê arquivos grandes a cada tick.
    @ObservationIgnored private var inspectedLocalSources: [UUID: CloudAudioDescriptor] = [:]

    init(store: CloudAutomaticProcessingStore = CloudAutomaticProcessingStore(
        database: CKContainer(identifier: "iCloud.com.miguelbastos.prometheus.sync").privateCloudDatabase), owner: UUID? = nil,
         enrichmentStore: CloudAutomaticProcessingStore? = nil, enricher: (any MacAutomaticEnriching)? = nil,
         acceptsWork: @escaping @MainActor () -> Bool = {
             UserDefaults.standard.object(forKey: "macAcceptAutomaticWork") as? Bool ?? true
         }, scheduleResources: (@MainActor () -> MacAutomaticResourceSnapshot)? = nil,
         resourcesAllowWork: @escaping @MainActor () -> Bool = {
             ProcessInfo.processInfo.thermalState != .serious && ProcessInfo.processInfo.thermalState != .critical
                 && !ProcessInfo.processInfo.isLowPowerModeEnabled
         }) {
        self.store = store
        self.enrichmentStore = enrichmentStore ?? (enricher == nil ? store : CloudAutomaticProcessingStore(
            database: CKContainer(identifier: "iCloud.com.miguelbastos.prometheus.sync").privateCloudDatabase, enrichment: true))
        self.enricher = enricher
        self.resourcesAllowWork = resourcesAllowWork
        self.acceptsWork = acceptsWork
        if let scheduleResources { self.scheduleResources = scheduleResources }
        else {
            let resources = MacAutomaticResources()
            self.scheduleResources = { resources.snapshot() }
        }
        if let owner { self.owner = owner }
        else if let value = UserDefaults.standard.string(forKey: "automaticMacDeviceID").flatMap(UUID.init(uuidString:)) { self.owner = value }
        else { let value = UUID(); self.owner = value; UserDefaults.standard.set(value.uuidString, forKey: "automaticMacDeviceID") }
    }

    func status(for envelope: CloudRecordingEnvelope, library: CloudLibraryViewModel) -> MacAutomaticFeedback? {
        _ = statusRevision
        guard !library.deletedRecordingIDs.contains(envelope.id) else { return nil }
        let saved = feedbackSources[envelope.id] == MacAutomaticFeedbackSource(envelope) ? feedback[envelope.id] : nil
        guard saved != nil || envelope.enrichmentWorkKey() != nil else { return nil }
        if saved?.step == .completed { return saved }
        func waiting(_ detail: String) -> MacAutomaticFeedback { .init(step: .waiting, detail: detail, running: false) }
        if !library.syncEnabled { return waiting("Sincronização pausada. Ative-a em Ajustes para retomar a fila; etapas salvas permanecem neste Mac.") }
        if !acceptsWork() { return waiting("Automação desativada. Ative Processar automaticamente neste Mac em Ajustes ou use as ações manuais.") }
        if library.captureIsActive() { return waiting("A gravação tem prioridade. A fila será retomada depois de salvar a captura.") }
        if library.pendingCaptureIDs.contains(envelope.id) {
            return waiting("Aguardando concluir o envio desta reunião ao iCloud. O processamento começará automaticamente após a confirmação; o áudio está salvo neste Mac.")
        }
        if !resourcesAllowWork() { return waiting("Aguardando temperatura e energia adequadas. O Modo Pouca Energia também pausa a fila.") }
        if library.syncWarning != nil { return waiting("iCloud indisponível. A fila tentará novamente quando a sincronização retornar; o progresso local foi preservado.") }
        if envelope.macWorkRequest != nil && !scheduleAllows(envelope) {
            return waiting(envelope.macWorkRequest?.schedule == "wifiAndCharging"
                ? "Conecte este Mac à alimentação externa e a uma rede Wi‑Fi para retomar."
                : "Conecte este Mac à alimentação externa para retomar.")
        }
        if let activeRecordingID, activeRecordingID != envelope.id { return waiting("Outra reunião está sendo processada neste Mac. Esta aguarda sua vez.") }
        if let saved { return saved }
        return waiting("Pedido recebido. Mantenha o Prometheus aberto neste Mac; a fila verifica automaticamente os pedidos e o progresso salvo.")
    }

    func retry(_ envelope: CloudRecordingEnvelope, library: CloudLibraryViewModel, transcription: MacTranscriptionCoordinator) {
        guard let current = library.recordings.first(where: { $0.id == envelope.id }), current.envelope == envelope,
              status(for: envelope, library: library)?.step == .retry,
              task == nil, !transcription.isBusy else { return }
        retryAfter[envelope.id] = nil
        tick(library: library, transcription: transcription)
    }

    private func report(_ step: MacAutomaticStep, envelope: CloudRecordingEnvelope, detail: String? = nil,
                        running: Bool = true, retryAt: Date? = nil) {
        message = detail ?? step.rawValue
        feedbackSources[envelope.id] = .init(envelope)
        feedback[envelope.id] = .init(step: step, detail: message, running: running, retryAt: retryAt)
    }

    private func reportEnrichmentProgress(_ step: MacAutomaticStep, envelope: CloudRecordingEnvelope) {
        guard !Task.isCancelled, activeRecordingID == envelope.id,
              feedbackSources[envelope.id] == MacAutomaticFeedbackSource(envelope) else { return }
        report(step, envelope: envelope)
    }

    private func friendlyError(_ error: any Error) -> String {
        if (error as? CloudMacWorkError) == .sourceNotPublished {
            return "Aguardando a reunião ficar disponível no iCloud. A fila tentará novamente automaticamente; o áudio e as etapas locais foram preservados."
        }
        if error is CancellationError { return "Etapa pausada; o progresso salvo será reutilizado na próxima tentativa." }
        if error is MacTranscriptionError || error is MacRefinementError || error is MacAutomaticDeliveryError || error is MeetingAnalysisWorkError {
            return error.localizedDescription
        }
        if let error = error as? CKError, error.code == .notAuthenticated {
            return "Entre no iCloud nos Ajustes do Sistema para retomar o envio."
        }
        if error is CKError || error is URLError {
            return "Não foi possível acessar os recursos necessários. Verifique a conexão e o iCloud; as etapas já salvas permanecem neste Mac."
        }
        if error is CloudMacWorkError { return "O pedido mudou ou está em uso por outro executor. A fila verificará novamente antes de publicar." }
        return "Não foi possível concluir esta etapa. O áudio e o progresso salvo foram preservados; tente novamente."
    }

    private func requiresAnalysisReview(_ error: any Error) -> Bool {
        if case MacRefinementError.invalidOutput = error { return true }
        // Repetir uma extração inválida ou sem orçamento a cada cinco minutos
        // não é recuperação de rede e deixava a fila ocupada por horas.
        if error is MeetingAnalysisWorkError { return true }
        return false
    }

    func tick(library: CloudLibraryViewModel, transcription: MacTranscriptionCoordinator) {
        statusRevision &+= 1
        feedback = feedback.filter { !library.deletedRecordingIDs.contains($0.key) }
        feedbackSources = feedbackSources.filter { !library.deletedRecordingIDs.contains($0.key) }
        guard library.syncEnabled, acceptsWork(), task == nil, !library.captureIsActive(), !transcription.isBusy, library.syncWarning == nil,
              resourcesAllowWork() else { return }
        let now = Date()
        let pending = library.recordings.sorted(by: { $0.envelope.createdAt < $1.envelope.createdAt }).filter {
            $0.envelope.automaticWorkKey(now: now) != nil
                && !library.pendingCaptureIDs.contains($0.id)
                && !initialDone.contains($0.envelope.automaticWorkKey(now: now)!)
                && ($0.envelope.macWorkRequest?.fallbackAt.timeIntervalSince(now) ?? 0) > 15
                && (retryAfter[$0.id] ?? .distantPast) <= now
                && !library.deletedRecordingIDs.contains($0.id)
        }
        let initial = pending.first(where: { scheduleAllows($0.envelope) })
        let followUp = enricher == nil ? nil : library.recordings.first(where: {
            $0.envelope.enrichmentWorkKey() != nil && scheduleAllows($0.envelope)
                && !library.pendingCaptureIDs.contains($0.id)
                && !enrichmentDone.contains($0.envelope.enrichmentWorkKey()!)
                && !library.deletedRecordingIDs.contains($0.id) && (retryAfter[$0.id] ?? .distantPast) <= now
        })
        let localCandidates = enricher == nil ? [] : library.recordings.filter {
            guard $0.envelope.state != "restored", $0.envelope.macWorkRequest == nil, case .imported = $0.state,
                  (retryAfter[$0.id] ?? .distantPast) <= now, !library.deletedRecordingIDs.contains($0.id) else { return false }
            if let checkpoint = transcription.checkpoints[$0.id] {
                return checkpoint.isComplete && !localDone.contains(checkpoint.transcriptID)
            }
            return inspectedLocalSources[$0.id] != $0.envelope.audio
        }
        guard let candidate = initial ?? followUp ?? localCandidates.first else {
            if let waiting = pending.first {
                message = waiting.envelope.macWorkRequest?.schedule == "wifiAndCharging"
                    ? "Aguardando Wi‑Fi e alimentação externa neste Mac"
                    : "Aguardando alimentação externa neste Mac"
            }
            return
        }
        activeRecordingID = candidate.id
        message = initial != nil ? "Verificando pedido de transcrição do iPhone"
            : followUp != nil ? "Verificando refinamento pendente" : "Retomando etapas salvas neste Mac"
        report(.verifying, envelope: candidate.envelope, detail: message)
        task = Task { [self] in
            defer {
                if let id = activeRecordingID, feedback[id]?.running == true,
                   let current = library.recordings.first(where: { $0.id == id }) {
                    report(.waiting, envelope: current.envelope,
                        detail: "Etapas salvas preservadas. A fila reavaliará as condições antes de continuar.", running: false)
                }
                activeRecordingID = nil; task = nil
            }
            if initial != nil { await run(candidate.envelope, library: library, transcription: transcription) }
            else if followUp != nil { await enrich(candidate.envelope, library: library, transcription: transcription) }
            else {
                // O coordenador nasce vazio após relançar. Recupera somente o
                // progresso deste áudio; ausência/trechos parciais NÃO iniciam STT.
                for saved in localCandidates {
                    activeRecordingID = saved.id
                    guard !Task.isCancelled, library.syncEnabled, acceptsWork(), resourcesAllowWork(),
                          !library.captureIsActive(), !transcription.isBusy else { return }
                    if transcription.checkpoints[saved.id] == nil {
                        await transcription.load(saved.envelope)
                    }
                    guard !Task.isCancelled, library.syncEnabled, acceptsWork(), resourcesAllowWork(),
                          !library.captureIsActive(), !transcription.isBusy else { return }
                    inspectedLocalSources[saved.id] = saved.envelope.audio
                    guard transcription.checkpoints[saved.id]?.isComplete == true,
                          !library.deletedRecordingIDs.contains(saved.id) else {
                        if feedback[saved.id]?.step == .verifying {
                            feedback[saved.id] = nil; feedbackSources[saved.id] = nil
                        }
                        continue
                    }
                    await enrichLocal(saved.envelope, library: library, transcription: transcription)
                    break
                }
            }
        }
    }

    private func enrichLocal(_ envelope: CloudRecordingEnvelope, library: CloudLibraryViewModel,
                             transcription: MacTranscriptionCoordinator) async {
        guard let enricher, let checkpoint = transcription.checkpoints[envelope.id],
              let current = library.recordings.first(where: { $0.id == envelope.id }),
              case let .imported(directory) = current.state,
              transcription.beginSpeakerIdentification(for: envelope.id) else { return }
        let id = envelope.id
        let store = transcription.checkpointStore
        let profile = MacRefinementProfile(rawValue: UserDefaults.standard.string(forKey: "macRefinementProfile") ?? "quality") ?? .quality
        let generation = Task { [weak self] in try await enricher.enrich(envelope: envelope,
            url: directory.appendingPathComponent("audio.m4a"), store: store, profile: profile,
            progress: { [weak self] step in await self?.reportEnrichmentProgress(step, envelope: envelope) }) }
        let monitor = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                if !library.syncEnabled || !acceptsWork() || !resourcesAllowWork() || library.captureIsActive()
                    || library.deletedRecordingIDs.contains(id) { generation.cancel(); return }
            }
        }
        defer { monitor.cancel(); generation.cancel() }
        do {
            report(.enriching, envelope: envelope)
            let result = try await withTaskCancellationHandler { try await generation.value }
                onCancel: { generation.cancel() }
            try Task.checkCancellation()
            guard library.syncEnabled, acceptsWork(), resourcesAllowWork(), !library.captureIsActive(),
                  !library.deletedRecordingIDs.contains(id),
                  library.recordings.first(where: { $0.id == id })?.envelope.audio == envelope.audio,
                  let latest = try await store.load(for: envelope), latest.transcriptID == checkpoint.transcriptID else {
                throw CloudMacWorkError.stale
            }
            report(.publishing, envelope: envelope)
            guard await library.sendTranscription(latest, version: result) else {
                throw MacAutomaticDeliveryError.notSaved
            }
            localDone.insert(checkpoint.transcriptID)
            report(.completed, envelope: envelope, detail: "Resumo e falantes salvos; envio da versão gerenciado pela fila local", running: false)
        } catch {
            let review = requiresAnalysisReview(error)
            retryAfter[id] = review ? .distantFuture : .now.addingTimeInterval(300)
            message = friendlyError(error)
            report(.retry, envelope: envelope, detail: message, running: false, retryAt: review ? nil : retryAfter[id])
        }
        transcription.endSpeakerIdentification(for: id)
        await transcription.load(envelope)
    }

    private func scheduleAllows(_ envelope: CloudRecordingEnvelope) -> Bool {
        guard let raw = envelope.macWorkRequest?.schedule, let schedule = CloudMacWorkSchedule(rawValue: raw) else { return false }
        if schedule == .automatic { return true }
        let resources = scheduleResources()
        return schedule.permits(externalPower: resources.externalPower, wifi: resources.wifi)
    }

    private func run(_ envelope: CloudRecordingEnvelope, library: CloudLibraryViewModel,
                     transcription: MacTranscriptionCoordinator) async {
        guard library.syncEnabled, acceptsWork(), resourcesAllowWork(), scheduleAllows(envelope) else { return }
        let id = envelope.recordingID
        let session = AutomaticRunSession()
        var heartbeat: Task<Void, Never>?
        defer { heartbeat?.cancel() }
        do {
            guard let acquired = try await store.acquire(envelope, owner: owner) else {
                if let status = try await store.status(for: envelope), status.completedResult != nil {
                    initialDone.insert(status.workKey); retryAfter[id] = .now
                    report(.initialDelivered, envelope: envelope, detail: "Transcrição inicial já disponível no iCloud. As etapas seguintes serão verificadas pela fila.", running: false)
                    return
                }
                retryAfter[id] = .now.addingTimeInterval(60)
                report(.waiting, envelope: envelope, detail: "Aguardando disponibilidade do pedido no iCloud. A fila consultará novamente.", running: false, retryAt: retryAfter[id])
                return
            }
            session.lease = acquired
            heartbeat = Task { [self] in
                do {
                    while !Task.isCancelled {
                        try await Task.sleep(for: .seconds(20))
                        guard library.syncEnabled, acceptsWork(), !library.captureIsActive(), !library.deletedRecordingIDs.contains(id),
                              resourcesAllowWork(), scheduleAllows(envelope),
                              let current = session.lease else { throw CloudMacWorkError.stale }
                        session.lease = try await store.renew(current, envelope: envelope)
                    }
                } catch is CancellationError { /* cancel normal antes da publicação */ }
                catch {
                    session.ownershipLost = true
                    if session.ownsTranscription { transcription.cancel() }
                }
            }
            guard library.syncEnabled, acceptsWork(), !library.captureIsActive(), resourcesAllowWork(), scheduleAllows(envelope) else { throw CloudMacWorkError.stale }
            report(.downloading, envelope: envelope)
            if let current = library.recordings.first(where: { $0.id == id }), case .imported = current.state {}
            else { report(.downloading, envelope: envelope); await library.importAudio(for: id, reportErrors: false) }
            try Task.checkCancellation()
            guard library.syncEnabled, acceptsWork(), resourcesAllowWork(), scheduleAllows(envelope), !session.ownershipLost, !library.captureIsActive(), !transcription.isBusy,
                  let current = library.recordings.first(where: { $0.id == id }),
                  current.envelope.automaticWorkKey(now: .now) == envelope.automaticWorkKey(now: .now),
                  let key = envelope.automaticWorkKey(now: .now), key == acquired.workKey,
                  case let .imported(directory) = current.state else { throw CloudMacWorkError.stale }
            await transcription.load(envelope)
            guard !transcription.isBusy, !library.captureIsActive(), library.syncEnabled, acceptsWork(), resourcesAllowWork(), scheduleAllows(envelope) else { throw CloudMacWorkError.busy }
            if let checkpoint = transcription.checkpoints[id] {
                let expectedLocale = envelope.languageIdentifier ?? envelope.macWorkRequest?.languageIdentifier ?? "pt-BR"
                guard checkpoint.sourceTranscriptID == nil, checkpoint.localeIdentifier == expectedLocale else {
                    throw MacTranscriptionError.invalidCheckpoint
                }
            }
            report(.transcribing, envelope: envelope)
            session.ownsTranscription = true
            transcription.start(envelope, url: directory.appendingPathComponent("audio.m4a"))
            while transcription.activeRecordingID == id {
                try await Task.sleep(for: .milliseconds(250))
                guard library.syncEnabled, acceptsWork(), resourcesAllowWork(), scheduleAllows(envelope), !library.captureIsActive(), !library.deletedRecordingIDs.contains(id), !session.ownershipLost,
                      envelope.automaticWorkKey(now: .now) == acquired.workKey else {
                    throw CloudMacWorkError.stale
                }
            }
            session.ownsTranscription = false
            guard let checkpoint = transcription.checkpoints[id], checkpoint.isComplete,
                  checkpoint.matches(envelope), checkpoint.sourceTranscriptID == nil else { throw MacTranscriptionError.invalidCheckpoint }
            heartbeat?.cancel(); await heartbeat?.value; heartbeat = nil
            guard library.syncEnabled, acceptsWork(), resourcesAllowWork(), scheduleAllows(envelope), !library.captureIsActive(), !session.ownershipLost, let currentLease = session.lease else { throw CloudMacWorkError.stale }
            let renewed = try await store.renew(currentLease, envelope: envelope)
            session.lease = renewed
            guard library.syncEnabled, acceptsWork(), resourcesAllowWork(), scheduleAllows(envelope), !library.captureIsActive() else { throw CloudMacWorkError.stale }
            let result = CloudMacTranscription(schemaVersion: 2, recordingID: id, sourceTranscriptID: nil,
                sourceAudio: envelope.audio, createdAt: .now, transcript: checkpoint.transcript)
            report(.publishing, envelope: envelope)
            try await store.complete(renewed, envelope: envelope, result: result)
            initialDone.insert(acquired.workKey)
            report(.initialDelivered, envelope: envelope, detail: "Transcrição inicial salva no iCloud para o iPhone receber. Resumo e falantes entram na etapa seguinte.", running: false)
            retryAfter[id] = .now
        } catch {
            if session.ownsTranscription { transcription.cancel() }
            heartbeat?.cancel(); await heartbeat?.value; heartbeat = nil
            if library.syncEnabled, let lease = session.lease { await store.release(lease) }
            let waitingForResources = !resourcesAllowWork() || !scheduleAllows(envelope)
            let awaitingPublication = (error as? CloudMacWorkError) == .sourceNotPublished
            retryAfter[id] = .now.addingTimeInterval(waitingForResources || awaitingPublication ? 15 : 120)
            message = awaitingPublication ? friendlyError(error) : waitingForResources
                ? "Progresso preservado; aguardando as condições da agenda neste Mac"
                : "Progresso preservado; nova tentativa automática enquanto o pedido estiver válido"
            report(.retry, envelope: envelope, detail: message, running: false, retryAt: retryAfter[id])
        }
    }

    private func enrich(_ envelope: CloudRecordingEnvelope, library: CloudLibraryViewModel,
                        transcription: MacTranscriptionCoordinator) async {
        guard let enricher, let key = envelope.enrichmentWorkKey() else { return }
        let id = envelope.id
        var lease: CloudMacWorkLease?
        var heartbeat: Task<Void, Never>?
        var inference: Task<CloudMacTranscription, Error>?
        var ownsSTT = false
        var ownsEnrichment = false
        defer {
            heartbeat?.cancel(); inference?.cancel()
            if ownsEnrichment { transcription.endSpeakerIdentification(for: id) }
        }
        func eligible() -> Bool {
            library.syncEnabled && acceptsWork() && resourcesAllowWork() && scheduleAllows(envelope)
                && !library.captureIsActive() && !library.deletedRecordingIDs.contains(id)
                && library.recordings.first(where: { $0.id == id }).map {
                    $0.envelope.audio == envelope.audio && $0.envelope.transcript == envelope.transcript
                        && $0.envelope.macWorkRequest == envelope.macWorkRequest && $0.envelope.originDevice == envelope.originDevice
                } == true
        }
        do {
            guard eligible() else { throw CloudMacWorkError.stale }
            guard let acquired = try await enrichmentStore.acquire(envelope, owner: owner) else {
                if let status = try await enrichmentStore.status(for: envelope), status.completedResult != nil {
                    enrichmentDone.insert(key)
                    report(.completed, envelope: envelope, detail: "Resultado refinado já disponível no iCloud; não é necessário gerar novamente.", running: false)
                } else {
                    report(.waiting, envelope: envelope, detail: "Aguardando a transcrição inicial ou a disponibilidade do pedido no iCloud.", running: false, retryAt: .now.addingTimeInterval(60))
                }
                retryAfter[id] = .now.addingTimeInterval(60); return
            }
            lease = acquired
            // A posse é renovada durante TODAS as fases, não apenas o STT.
            heartbeat = Task { [self] in
                do {
                    while !Task.isCancelled {
                        try await Task.sleep(for: .seconds(20))
                        guard eligible(), let current = lease else { throw CloudMacWorkError.stale }
                        lease = try await enrichmentStore.renew(current, envelope: envelope)
                    }
                } catch is CancellationError {} catch { self.task?.cancel() }
            }
            if let current = library.recordings.first(where: { $0.id == id }), case .imported = current.state {}
            else { report(.downloading, envelope: envelope); await library.importAudio(for: id, reportErrors: false) }
            guard eligible(), !transcription.isBusy,
                  let current = library.recordings.first(where: { $0.id == id }),
                  case let .imported(directory) = current.state else { throw CloudMacWorkError.stale }
            try await transcription.checkpointStore.bindAutomaticSource(envelope)
            await transcription.load(envelope)
            guard eligible(), !transcription.isBusy else { throw CloudMacWorkError.stale }
            let url = directory.appendingPathComponent("audio.m4a")
            if transcription.checkpoints[id]?.isComplete != true {
                report(.transcribing, envelope: envelope)
                ownsSTT = true
                transcription.start(envelope, url: url)
                while transcription.activeRecordingID == id {
                    try await Task.sleep(for: .milliseconds(250))
                    guard eligible() else { throw CloudMacWorkError.stale }
                }
                ownsSTT = false
            }
            guard eligible(), let checkpoint = transcription.checkpoints[id], checkpoint.isComplete,
                  checkpoint.sourceTranscriptID == envelope.transcript?.id,
                  transcription.beginSpeakerIdentification(for: id) else { throw MacTranscriptionError.invalidCheckpoint }
            ownsEnrichment = true
            report(.enriching, envelope: envelope)
            let store = transcription.checkpointStore
            let profile = MacRefinementProfile(rawValue: envelope.macWorkRequest?.profile ?? "quality") ?? .quality
            let generation = Task { [weak self] in try await enricher.enrich(envelope: envelope, url: url, store: store, profile: profile,
                progress: { [weak self] step in await self?.reportEnrichmentProgress(step, envelope: envelope) }) }
            inference = generation
            // Observa recursos também enquanto o framework executa a inferência.
            let monitor = Task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(250))
                    if !eligible() { generation.cancel(); return }
                }
            }
            defer { monitor.cancel() }
            let result = try await withTaskCancellationHandler { try await generation.value }
                onCancel: { generation.cancel() }
            try Task.checkCancellation()
            guard eligible(), let currentLease = lease else { throw CloudMacWorkError.stale }
            heartbeat?.cancel(); await heartbeat?.value; heartbeat = nil
            let renewed = try await enrichmentStore.renew(currentLease, envelope: envelope)
            guard eligible() else { throw CloudMacWorkError.stale }
            report(.publishing, envelope: envelope)
            try await enrichmentStore.complete(renewed, envelope: envelope, result: result)
            enrichmentDone.insert(key)
            transcription.endSpeakerIdentification(for: id); ownsEnrichment = false
            await transcription.load(envelope)
            report(.completed, envelope: envelope, detail: "Resumo e falantes salvos no iCloud. O iPhone receberá a versão ao sincronizar, sem substituir a sua escolha principal.", running: false)
        } catch {
            inference?.cancel()
            if ownsSTT { transcription.cancel() }
            heartbeat?.cancel(); await heartbeat?.value; heartbeat = nil
            if library.syncEnabled, let lease { await enrichmentStore.release(lease) }
            let review = requiresAnalysisReview(error)
            retryAfter[id] = review ? .distantFuture : .now.addingTimeInterval((error as? CloudMacWorkError) == .sourceNotPublished ? 15 : eligible() ? 300 : 15)
            message = friendlyError(error)
            report(.retry, envelope: envelope, detail: message, running: false, retryAt: review ? nil : retryAfter[id])
        }
    }
}
