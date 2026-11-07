import AVFoundation
import SwiftData
import SwiftUI
import AppIntents
import UIKit

struct RecordView: View {
    var startOnAppear = false
    var onSaved: ((UUID) -> Void)?
    @State private var didRequestStart = false
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @Environment(RecordingEngine.self) private var engine
    @State private var title = ""
    @State private var pendingDraft: RecordingDraft?
    @State private var showingRecovery = false
    @State private var saveError: String?
    @ScaledMetric(relativeTo: .largeTitle) private var timerFontSize = 52.0
    @Environment(ProcessingCoordinator.self) private var processing
    @Environment(CloudRecordingSyncCoordinator.self) private var cloudSync
    @AppStorage("processingProfile") private var profileRaw = ProcessingProfile.balanced.rawValue
    @AppStorage("processingPreference") private var preferenceRaw = ProcessingPreference.iPhoneFirst.rawValue
    @AppStorage("processingSchedule") private var scheduleRaw = ProcessingSchedule.automatic.rawValue
    @AppStorage("deferBelowTwentyPercent") private var deferBelowTwentyPercent = true
    @AppStorage("transcriptionLocale") private var transcriptionLocaleIdentifier = "pt-BR"
    @AppStorage("cloudSyncEnabled") private var cloudSyncEnabled = true
    @State private var resources = ResourceMonitor()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 24) {
                Image(systemName: icon)
                    .font(.system(size: 64, weight: .regular))
                    .foregroundStyle(color)
                    .accessibilityHidden(true)
                Text(timeString(engine.elapsed))
                    .font(.system(size: timerFontSize, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
                    .accessibilityLabel("Duração da gravação")
                    .accessibilityValue(timeString(engine.elapsed))
                Text(statusText)
                    .font(.headline)
                    .multilineTextAlignment(.center)
                if isRecordingOrPaused {
                    AudioLevelMeter(level: engine.inputLevel)
                        .accessibilityLabel("Nível de entrada do microfone")
                        .accessibilityValue("\(Int(engine.inputLevel * 100)) por cento")
                }
                if let notice = engine.statusNotice {
                    Label(notice, systemImage: "info.circle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)
                }
                if case .failed(let error) = engine.state { Text(error).foregroundStyle(.red).multilineTextAlignment(.center).padding(.horizontal) }
                if let saveError {
                    Text(saveError)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)
                }
                }
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 24)
                .padding(.vertical, 40)
            }
            .defaultScrollAnchor(.center, for: .alignment)
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 12) {
                    if isRecordingOrPaused {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 16) { captureControls }
                                .fixedSize(horizontal: true, vertical: false)
                            VStack(spacing: 12) { captureControls }
                        }
                    } else {
                        if engine.recoverableDraft != nil {
                            Button("Resolver gravação recuperada") {
                                showingRecovery = true
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.large)
                        } else {
                            RecordingStartButton(busy: engine.state == .requestingPermission) { Task { await engine.start() } }
                        }
                    }
                    Text(isRecordingOrPaused ? "Ao parar, a gravação é salva automaticamente." : "O microfone só é ativado ao iniciar.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 24)
                .padding(.vertical, 20)
                .background(.bar)
            }
            .navigationTitle("Gravar")
            .task {
                engine.recoverAfterLaunch()
                showingRecovery = engine.recoverableDraft != nil
                if startOnAppear, !didRequestStart, engine.recoverableDraft == nil {
                    didRequestStart = true
                    await engine.start()
                }
            }
            .onChange(of: scenePhase) { _, phase in
                switch phase {
                case .background:
                    engine.movedToBackground()
                case .active:
                    engine.returnedToForeground()
                case .inactive:
                    break
                @unknown default:
                    break
                }
            }
            .onChange(of: engine.liveActivityStopRequest) { _, _ in
                stopAndSave()
            }
            .confirmationDialog("Gravação recuperada", isPresented: $showingRecovery, titleVisibility: .visible) {
                Button("Salvar gravação recuperada") { restoreDraft() }
                Button("Descartar áudio recuperado", role: .destructive) { discardRecoveredDraft() }
            } message: {
                Text("Encontramos um áudio local de uma gravação que não terminou de ser salva.")
            }
        }
    }

    private var isRecordingOrPaused: Bool { engine.state == .recording || engine.state == .paused || engine.state == .interrupted }
    private var captureControls: some View {
        Group {
            Button(engine.state == .recording ? "Pausar" : "Retomar",
                   systemImage: engine.state == .recording ? "pause.fill" : "mic.fill") {
                engine.state == .recording ? engine.pause() : engine.resume()
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .disabled(engine.isFinalizing)
            Button("Parar e salvar", systemImage: "stop.fill", role: .destructive) { stopAndSave() }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(engine.isFinalizing)
        }
    }
    private var icon: String {
        switch engine.state {
        case .recording: "waveform.circle.fill"
        case .paused: "pause.circle.fill"
        case .interrupted: "exclamationmark.circle"
        default: "mic.circle"
        }
    }
    private var color: Color { engine.state == .recording ? .red : isRecordingOrPaused ? .orange : .accentColor }
    private var statusText: String {
        if engine.isFinalizing { return "Salvando a gravação…" }
        return switch engine.state { case .recording: "Gravando"; case .paused: "Gravação pausada"; case .interrupted: "Gravação interrompida"; case .requestingPermission: "Solicitando acesso ao microfone"; default: "Pronto para gravar" }
    }
    private var defaultTitle: String { "Reunião de \(Date.now.formatted(date: .abbreviated, time: .shortened))" }

    private func stopAndSave() {
        Task {
            guard let draft = await engine.stop() else { return }
            pendingDraft = draft
            title = defaultTitle
            saveDraft()
        }
    }
    private func saveDraft() {
        guard let pendingDraft else { return }
        let originalAudioPath = RecordingFileManager.persistentPath(for: pendingDraft.url)

        // A restauração pode ser apresentada novamente caso o SwiftUI
        // reconstrua a tela. A sessão e o arquivo são a mesma captura, então
        // nunca criamos uma segunda reunião para eles.
        let descriptor = FetchDescriptor<Recording>()
        if let existing = try? modelContext.fetch(descriptor).first(where: {
            $0.captureSessionID == pendingDraft.sessionID || $0.originalAudioPath == originalAudioPath
        }) {
            engine.markSaved(pendingDraft)
            self.pendingDraft = nil
            saveError = nil
            // A existência já persistida é suficiente: não recriamos job,
            // áudio ou resultados e preservamos a referência original.
            onSaved?(existing.id)
            return
        }

        let recording = Recording(
            title: title,
            createdAt: pendingDraft.createdAt,
            duration: pendingDraft.duration,
            originalAudioPath: originalAudioPath,
            captureSessionID: pendingDraft.sessionID
        )
        recording.captureTimeZoneIdentifier = pendingDraft.timeZoneIdentifier
        let asset = RecordingFileManager.makeAsset(for: pendingDraft)
        asset.recording = recording
        recording.audioAsset = asset
        modelContext.insert(recording)
        modelContext.insert(asset)
        do {
            try modelContext.save()
        } catch {
            modelContext.rollback()
            saveError = "Não foi possível salvar a reunião local. O áudio continua preservado e pode ser tentado novamente."
            return
        }
        engine.markSaved(pendingDraft)
        let profile = ProcessingProfile(rawValue: profileRaw) ?? .balanced
        let preference = ProcessingPreference(rawValue: preferenceRaw) ?? .iPhoneFirst
        resources.refresh()
        Task {
            await processing.startAfterRecordingIsSaved(
                recording: recording,
                in: modelContext,
                profile: profile,
                preference: preference,
                policy: ProcessingPolicyConfiguration(
                    schedule: ProcessingSchedule(rawValue: scheduleRaw) ?? .automatic,
                    deferBelowTwentyPercent: deferBelowTwentyPercent
                ),
                resources: resources.processingSnapshot,
                locale: transcriptionLocaleIdentifier == "automatic"
                    ? nil
                    : Locale(identifier: transcriptionLocaleIdentifier)
            )
            await cloudSync.syncIfNeeded(
                recording: recording,
                in: modelContext,
                enabled: cloudSyncEnabled
            )
        }
        self.pendingDraft = nil
        saveError = nil
        onSaved?(recording.id)
    }

    private func discardDraft() {
        if let pendingDraft { engine.discard(pendingDraft) }
        pendingDraft = nil
    }

    private func restoreDraft() {
        guard let draft = engine.recoverableDraft else { return }
        Task {
            do {
                pendingDraft = try await engine.prepareRecoveredDraft(draft)
                title = "Gravação recuperada de \(draft.createdAt.formatted(date: .abbreviated, time: .shortened))"
                saveDraft()
            } catch {
                saveError = "Não foi possível finalizar a gravação recuperada. Todos os trechos foram preservados para tentar novamente."
            }
        }
    }

    private func discardRecoveredDraft() {
        if let draft = engine.recoverableDraft { engine.discard(draft) }
    }
}

struct AudioLevelMeter: View {
    let level: Float

    var body: some View {
        HStack(alignment: .center, spacing: 4) {
            ForEach(0..<16, id: \.self) { index in
                Capsule()
                    .fill(Float(index) / 16 < level ? Color.red : Color.secondary.opacity(0.2))
                    .frame(width: 5, height: CGFloat(8 + (index % 5) * 5))
            }
        }
        .animation(.easeOut(duration: 0.15), value: level)
    }
}

struct LibraryView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(CloudRecordingSyncCoordinator.self) private var cloudSync
    @AppStorage("cloudSyncEnabled") private var cloudSyncEnabled = true
    @Query(sort: \Recording.createdAt, order: .reverse) private var recordings: [Recording]
    @State private var searchText = ""
    @State private var state: LibraryViewState
    @State private var showingAudioImport = false

    init(state: LibraryViewState = LibraryViewState()) {
        _state = State(initialValue: state)
    }

    var body: some View {
        NavigationStack(path: $state.path) {
                    List(rows) { recording in
                        NavigationLink(value: recording.id) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(recording.title).font(.headline)
                                Text("\(recording.createdAt.formatted(date: .abbreviated, time: .shortened)) · \(timeString(recording.duration))")
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                        .swipeActions(allowsFullSwipe: false) {
                            // O gesto apenas pede confirmação. .destructive aqui
                            // faria o UIKit iniciar uma remoção antes do alerta.
                            Button("Excluir") {
                                state.requestDeletion(recording)
                            }
                            .tint(.red)
                            .disabled(state.deletingIDs.contains(recording.id))
                            .accessibilityIdentifier("library.requestDeletion.\(recording.id)")
                        }
                    }
            .accessibilityIdentifier("library.recordings")
            .overlay {
                if rows.isEmpty {
                    ContentUnavailableView("Nenhuma reunião", systemImage: "waveform", description: Text("Suas gravações locais aparecerão aqui."))
                }
            }
            .navigationTitle("Biblioteca")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Importar áudio", systemImage: "square.and.arrow.down") { showingAudioImport = true }
                        .accessibilityIdentifier("library.importAudio")
                }
            }
            .sheet(isPresented: $showingAudioImport) {
                PhoneExternalAudioImportView { id in state.path = [id] }
            }
            .searchable(text: $searchText, prompt: "Buscar reuniões")
            .navigationDestination(for: UUID.self) { id in
                if let recording = availableRecordings.first(where: { $0.id == id }) {
                    MeetingDetailView(recording: recording)
                } else {
                    ContentUnavailableView("Reunião excluída", systemImage: "trash")
                }
            }
            .recordingDeletionAlert(presentation: $state.deletion) { id in
                Task { await state.confirmDeletion(id, cloud: cloudSync, context: modelContext, enabled: cloudSyncEnabled) }
            }
        }
        .onChange(of: availableRecordings.map(\.id)) { _, ids in
            state.retainNavigation(availableIDs: Set(ids))
        }
        .task {
            for recording in recordings {
                _ = RecordingFileManager.reconcileAudioLocation(for: recording, in: modelContext)
                _ = RecordingFileManager.reconcileDuration(for: recording, in: modelContext)
            }
        }
        .task(id: MeetingReviewNavigation.shared.revision) {
            let navigation = MeetingReviewNavigation.shared
            guard navigation.pending else { return }
            searchText = ""
            let candidates = recordings.filter { !cloudSync.deletedRecordingIDs.contains($0.id) }
            let target = candidates.first { MeetingVersionSelection.resolve($0).analysis != nil } ?? candidates.first
            navigation.targetRecordingID = target?.id
            state.path = target.map { [$0.id] } ?? []
            navigation.pending = false
        }
    }

    private var availableRecordings: [Recording] {
        recordings.filter { $0.modelContext != nil && !cloudSync.deletedRecordingIDs.contains($0.id) }
    }

    private var rows: [LibraryRowSnapshot] {
        availableRecordings.filter {
            searchText.isEmpty || $0.title.localizedStandardContains(searchText) || $0.notes.localizedStandardContains(searchText)
        }.map(LibraryRowSnapshot.init)
    }
}

struct MeetingDetailView: View {
    let tabletSection: TabletMeetingSection?
    @Environment(CloudRecordingSyncCoordinator.self) private var cloudMetadataSync
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @Environment(ProcessingCoordinator.self) private var processing
    @Environment(RecordingEngine.self) private var recordingEngine
    let recording: Recording
    let playbackStartTime: TimeInterval?
    @AppStorage("processingProfile") private var profileRaw = ProcessingProfile.balanced.rawValue
    @AppStorage("processingPreference") private var preferenceRaw = ProcessingPreference.iPhoneFirst.rawValue
    @AppStorage("transcriptionLocale") private var transcriptionLocaleIdentifier = "pt-BR"
    @State private var playback = AudioPlaybackEngine()
    @State private var analysis = MeetingAnalysisCoordinator()
    @State private var capabilities = DeviceCapabilityService()
    @State private var resources = ResourceMonitor()
    @State private var editingTitle = false
    @State private var editedTitle = ""
    @State private var titleBeforeEditing = ""
    @State private var titleSaveError: String?
    @State private var isPreparingExport = false
    @State private var exportError: String?
    @State private var sharedExport: SharedMeetingExport?
    @State private var processingDeferredForCapture = false
    @State private var organizer = AppleOrganizerService()
    @State private var pendingReminderBatch: AppleReminderBatchDraft?
    @State private var pendingCalendarEvent: AppleCalendarEventDraft?
    @State private var calendarReviewQueue: [AppleCalendarEventDraft] = []
    @State private var selectedReminderSuggestionIDs = Set<UUID>()
    @State private var selectedCalendarSuggestionIDs = Set<UUID>()
    @State private var didApplySearchPlaybackPosition = false
    @State private var versionPresentation: MeetingVersionPresentation?
    @AppStorage("cloudSyncEnabled") private var organizerCloudEnabled = true
    @State private var organizerSourceAnalysis: CloudMeetingAnalysis?
    @State private var organizerSourceTranscriptID: UUID?
    @State private var organizerSourceCloudEnabled = true

    init(recording: Recording, playbackStartTime: TimeInterval? = nil, tabletSection: TabletMeetingSection? = nil) {
        self.recording = recording
        self.tabletSection = tabletSection
        self.playbackStartTime = SearchPlaybackPositionPolicy.position(
            for: playbackStartTime,
            duration: recording.duration
        )
    }

    var body: some View {
        ScrollViewReader { scroll in
        List {
            if tabletSection != nil {
                VStack(alignment: .leading, spacing: 8) {
                    Text(recording.title).font(.title.bold()).textSelection(.enabled)
                    Text("\(recording.createdAt.formatted(date: .abbreviated, time: .shortened)) · \(timeString(recording.duration))")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                .padding(.vertical, 12)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
            if tabletSection == .overview, let summary = latestAnalysis?.summary, !summary.isEmpty {
                Section("Resumo") { Text(summary).textSelection(.enabled) }
            }
            if tabletSection == nil || tabletSection == .overview {
            Section(ExternalAudioImport.localSourceURL(beside: recording.originalAudioURL) == nil ? "Áudio original" : "Áudio importado") {
                if let source = ExternalAudioImport.localSourceURL(beside: recording.originalAudioURL) {
                    ShareLink("Compartilhar arquivo recebido", item: source)
                }
                Label(audioStatusTitle, systemImage: recording.hasOriginalAudio ? "lock.fill" : "exclamationmark.triangle")
                Text("\(timeString(recording.duration)) · criado em \(recording.createdAt.formatted(date: .abbreviated, time: .shortened))")
                if recording.hasOriginalAudio {
                    if let playbackStartTime, didApplySearchPlaybackPosition {
                        VStack(alignment: .leading, spacing: 2) {
                            Label(
                                "Resultado da busca · \(timeString(playbackStartTime))",
                                systemImage: "play.circle"
                            )
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.tint)
                            Text("O áudio está pausado nesse ponto.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .combine)
                    }
                    if tabletSection == nil {
                    VStack(spacing: 14) {
                        Slider(
                            value: Binding(
                                get: { min(playback.elapsed, playbackDuration) },
                                set: { playback.seek(to: $0, audio: audioDescriptor) }
                            ),
                            in: 0...playbackDuration,
                            label: { Text("Posição da reprodução") }
                        )
                        .accessibilityValue("\(timeString(playback.elapsed)) de \(timeString(recording.duration))")

                        HStack {
                            Text(timeString(playback.elapsed))
                            Spacer()
                            Text("−\(timeString(playbackRemaining))")
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()

                        HStack {
                            Button {
                                playback.skip(by: -15, audio: audioDescriptor)
                            } label: {
                                Image(systemName: "gobackward.15")
                                    .font(.title2)
                                    .frame(minWidth: 44, minHeight: 44)
                            }
                            .accessibilityLabel("Voltar 15 segundos")

                            Spacer()

                            Button {
                                playback.toggle(audio: audioDescriptor)
                            } label: {
                                Image(systemName: isPlayingAudio ? "pause.fill" : "play.fill")
                                    .font(.title)
                                    .frame(minWidth: 36, minHeight: 36)
                            }
                            .buttonStyle(.borderedProminent)
                            .buttonBorderShape(.circle)
                            .controlSize(.extraLarge)
                            .accessibilityLabel(isPlayingAudio ? "Pausar áudio" : "Reproduzir áudio")

                            Spacer()

                            Button {
                                playback.skip(by: 15, audio: audioDescriptor)
                            } label: {
                                Image(systemName: "goforward.15")
                                    .font(.title2)
                                    .frame(minWidth: 44, minHeight: 44)
                            }
                            .accessibilityLabel("Avançar 15 segundos")
                        }
                        .buttonStyle(.plain)
                    }
                    }
                }
                if case .failed(let error) = playback.state { Text(error).font(.caption).foregroundStyle(.red) }
            }
            Section("Histórico de processamento") {
                if recording.processingJobs.isEmpty { Text("Os resultados aparecerão após o processamento.") }
                ForEach(recording.processingJobs) { job in
                    VStack(alignment: .leading) {
                        Text(jobStatusTitle(job))
                        Text(job.profile.title).font(.caption).foregroundStyle(.secondary)
                        if let fallback = job.fallbackAfter, job.state == .waitingForMac {
                            Text("Fallback no iPhone: \(fallback.formatted(date: .omitted, time: .shortened))").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            }
            if tabletSection == nil || tabletSection == .transcript {
            Section("Transcrição local") {
                if readingVersion.isMac {
                    Text("Versão do Mac salva neste aparelho").font(.footnote).foregroundStyle(.secondary)
                } else if capabilities.supportsSpeechTranscriber {
                    transcriptionStatus
                } else {
                    Label("Transcrição Apple indisponível neste dispositivo", systemImage: "exclamationmark.triangle")
                    Text("A gravação, biblioteca e reprodução continuam locais. Instale os assets de idioma compatíveis ou use um aparelho compatível para transcrever.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if !readingVersion.isMac, processing.liveRecordingID == recording.id,
                   case .failed(let message) = processing.transcriptionState {
                    Text(message).font(.footnote).foregroundStyle(.red)
                } else if !readingVersion.isMac,
                          let latestJob = recording.processingJobs.max(by: { $0.createdAt < $1.createdAt }),
                          latestJob.state == .failed, let message = latestJob.lastErrorMessage {
                    Text(message).font(.footnote).foregroundStyle(.red)
                }
                if !readingVersion.isMac, processingDeferredForCapture {
                    Text("A transcrição será iniciada depois que a gravação atual terminar.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            Section("Transcrição") {
                if MeetingVersionSelection.prefersMac(recording) {
                    Text(readingVersion.isMac ? "Versão do Mac · principal automática"
                        : "Transcrição do iPhone disponível enquanto aguardamos a versão do Mac.")
                        .font(.footnote).foregroundStyle(.secondary)
                } else if readingVersion.isMac || readingVersion.needsReview {
                    MeetingVersionHeader(isMac: readingVersion.isMac, disabled: isChangingVersionDisabled) {
                        versionPresentation = .restore(MeetingVersionSelection.choice(in: recording)?.id)
                    }
                }
                if let version = readingVersion.macVersion {
                    MacReceivedTranscriptView(version: version, onSeek: {
                        playback.play(audio: audioDescriptor, from: $0)
                    }, showsAnalysis: false)
                } else if let transcript = latestTranscript {
                    MeetingTranscriptView(
                        transcript: transcript,
                        speakers: recording.speakers,
                        onSeek: { playback.play(audio: audioDescriptor, from: $0) }
                    )
                } else if processing.liveRecordingID == recording.id,
                          !processing.liveTranscriptText.isEmpty {
                    FlowingTranscriptView(
                        fallbackText: processing.liveTranscriptText,
                        evidence: liveTranscriptEvidence,
                        participantNames: participantNames,
                        onSeek: { playback.play(audio: audioDescriptor, from: $0) }
                    )
                } else {
                    Text("A transcrição local aparecerá aqui, junto com referências ao áudio.")
                        .foregroundStyle(.secondary)
                }
            }
            }
            if tabletSection == nil || tabletSection == .speakers {
            Section("Falantes") {
                if let version = readingVersion.macVersion {
                    let names = (version.speakers ?? []).map { $0.displayName.isEmpty ? $0.localLabel : $0.displayName }.joined(separator: ", ")
                    Text(names.isEmpty ? "Sem vozes identificadas nesta versão." : names)
                        .foregroundStyle(.secondary)
                    Text(version.speakers == nil ? "Esta versão do Mac não inclui identificação de vozes. Os grupos do iPhone não são misturados com ela." : "Os nomes e as atribuições desta versão são revisados no Mac. Os grupos do iPhone foram preservados separadamente.")
                        .font(.footnote).foregroundStyle(.secondary)
                } else if recording.speakers.isEmpty {
                    Text("Adicione os nomes das pessoas presentes nesta reunião.")
                        .foregroundStyle(.secondary)
                } else {
                    Text(recording.speakers.map { $0.displayName.isEmpty ? $0.localLabel : $0.displayName }.joined(separator: ", "))
                        .foregroundStyle(.secondary)
                }
                NavigationLink(readingVersion.isMac ? "Gerenciar falantes da versão do iPhone" : "Gerenciar falantes") {
                    ParticipantsView(
                        recording: recording,
                        onPlaySample: { start, duration in
                            playback.play(audio: audioDescriptor, from: start)
                            Task {
                                try? await Task.sleep(for: .seconds(duration))
                                if playback.elapsed >= start,
                                   playback.elapsed <= start + duration + 1 {
                                    playback.stop()
                                }
                            }
                        }
                    )
                }
            }
            }
            if tabletSection == nil || tabletSection == .results {
            Section("Resultados") {
                if results.isEmpty {
                    Text("O resultado inicial aparecerá aqui após a transcrição local.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(results) { result in
                        DisclosureGroup(resultTitle(result)) {
                            Text(resultMetadata(result))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            if result.macTranscriptionData == nil, !result.summary.isEmpty { Text(result.summary).font(.subheadline) }
                            if let version = result.macTranscription {
                                Text("Versão separada do Mac. O texto e os falantes do iPhone foram preservados.")
                                    .font(.caption).foregroundStyle(.secondary)
                                if readingVersion.macVersion?.id == result.id {
                                    Text("Principal neste iPhone").font(.footnote.weight(.semibold))
                                } else if !MeetingVersionSelection.prefersMac(recording),
                                          MeetingVersionSelection.target(resultID: result.id, in: recording) != nil {
                                    MeetingVersionChoiceButton {
                                        if let target = MeetingVersionSelection.target(resultID: result.id, in: recording) {
                                            versionPresentation = .choose(target)
                                        }
                                    }
                                    .disabled(isChangingVersionDisabled)
                                }
                                MacReceivedTranscriptView(version: version, onSeek: {
                                    playback.play(audio: audioDescriptor, from: $0)
                                })
                            } else if !result.transcript.isEmpty { Text(result.transcript).font(.body) }
                        }
                    }
                }
            }
            Section("Anotações locais") {
                if readingVersion.isMac {
                    Text(latestAnalysis == nil ? "O resumo desta versão ainda não está disponível. A análise pode ser concluída no Mac." : "Resumo e sugestões vinculados à transcrição principal do Mac.")
                        .font(.footnote).foregroundStyle(.secondary)
                } else if capabilities.supportsAppleIntelligence {
                    analysisStatus
                } else {
                    Label(capabilities.intelligenceStatus.userMessage, systemImage: "brain.head.profile")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if let latestAnalysis {
                    if !latestAnalysis.summary.isEmpty {
                        Text(latestAnalysis.summary)
                    }
                    ForEach(AnalysisItemKind.allCases, id: \.self) { kind in
                        let items = latestAnalysis.items.filter { $0.kind == kind.rawValue }
                        if !items.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(kind.title).font(.caption).foregroundStyle(.secondary)
                                ForEach(items) { item in
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(item.text)
                                        if let timestamp = item.sourceTimestamp {
                                            Button(timeString(timestamp)) {
                                                playback.play(audio: audioDescriptor, from: timestamp)
                                            }
                                            .font(.caption)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            Section("Ações sugeridas") {
                if latestAnalysis != nil {
                    suggestedOrganizerActions
                } else {
                    Text("As sugestões de tarefas e agenda aparecem depois de uma transcrição válida e da análise local.")
                        .foregroundStyle(.secondary)
                }
            }
            .id("organizer-suggestions")
            }
            if tabletSection == nil || tabletSection == .overview {
            Section("Exportar") {
                Menu("Exportar uma cópia") {
                    ForEach(MeetingExportFormat.allCases) { format in
                        Button(format.title) { prepareExport(format) }
                            .disabled(isExportDisabled(for: format))
                    }
                }
                .disabled(isPreparingExport)
                if isPreparingExport {
                    HStack(spacing: 10) {
                        Image(systemName: "arrow.clockwise")
                            .foregroundStyle(.tint)
                        Text("Preparando cópia local")
                    }
                    .font(.footnote)
                    .accessibilityElement(children: .combine)
                }
                if let exportError {
                    Text(exportError).font(.footnote).foregroundStyle(.red)
                }
                Text("A cópia só é compartilhada se você escolher um destino na próxima tela.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if let data = recording.cloudMetadataStateData,
               let metadataState = try? JSONDecoder().decode(MeetingMetadataState.self, from: data),
               metadataState.isValid, !metadataState.conflicts.isEmpty {
                Section("Edições a revisar") {
                    MeetingMetadataConflictView(local: .init(title: recording.title, notes: recording.notes), state: metadataState) { field, keepLocal, version in
                        try cloudMetadataSync.resolveMeetingMetadata(field, keepLocal: keepLocal, expectedRemoteVersion: version,
                            recording: recording, in: modelContext)
                    }
                }
            }
            Section("Notas") { TextEditor(text: Bindable(recording).notes).frame(minHeight: 120) }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if tabletSection != nil, recording.hasOriginalAudio {
                TabletAudioPlaybackBar(playback: playback, audio: audioDescriptor, duration: playbackDuration)
            }
        }
        .navigationTitle(recording.title)
        .toolbar {
            Button("Editar") {
                editedTitle = recording.title
                titleBeforeEditing = recording.title
                titleSaveError = nil
                editingTitle = true
            }
        }
        .onDisappear { playback.stop() }
        .onAppear { resetSuggestedActionSelections() }
        .task {
            await recoverAndResumeProcessing()
            applySearchPlaybackPositionIfNeeded()
        }
        .onChange(of: latestAnalysis?.id) { _, _ in
            resetSuggestedActionSelections()
        }
        .onChange(of: readingVersion.transcript?.id) { _, _ in resetSuggestedActionSelections() }
        .meetingVersionConfirmation(presentation: $versionPresentation, onChoose: { target in
            Task { @MainActor in
                await Task.yield() // O sistema dispensa o alerta antes de uma eventual falha.
                do { try MeetingVersionSelection.choose(target, recording: recording, in: modelContext) }
                catch { versionPresentation = .failure(error.localizedDescription) }
            }
        }, onRestore: { choiceID in
            Task { @MainActor in
                await Task.yield()
                do { try MeetingVersionSelection.restorePhone(expectedChoiceID: choiceID, recording: recording, in: modelContext) }
                catch { versionPresentation = .failure(error.localizedDescription) }
            }
        })
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            Task {
                await recoverAndResumeProcessing()
            }
        }
        .sheet(isPresented: $editingTitle) {
            NavigationStack {
                Form {
                    TextField("Título da reunião", text: $editedTitle)
                    if let titleSaveError { Text(titleSaveError).foregroundStyle(.red) }
                }
                    .navigationTitle("Editar reunião")
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { editingTitle = false } }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Salvar") { saveTitle() }
                                .disabled(editedTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || editedTitle.count > 512)
                        }
                    }
            }
        }
        .sheet(item: $sharedExport) { export in
            MeetingExportShareSheet(fileURL: export.url, subject: recording.title)
        }
        .sheet(item: $pendingReminderBatch) { batch in
            AppleReminderBatchComposer(batch: batch, service: organizer,
                coordination: organizerSourceCloudEnabled ? CloudOrganizerCreationStore.live : nil,
                sourceIsCurrent: organizerSourceIsCurrent)
        }
        .sheet(item: $pendingCalendarEvent, onDismiss: presentNextCalendarEventIfNeeded) { draft in
            AppleCalendarEventEditor(draft: draft, service: organizer,
                coordination: organizerSourceCloudEnabled ? CloudOrganizerCreationStore.live : nil,
                sourceIsCurrent: organizerSourceIsCurrent)
        }
        .task(id: MeetingReviewNavigation.shared.revision) {
            guard MeetingReviewNavigation.shared.targetRecordingID == recording.id else { return }
            await Task.yield()
            scroll.scrollTo("organizer-suggestions", anchor: .top)
        }
        }
    }

    @ViewBuilder
    private var suggestedOrganizerActions: some View {
        if reminderSuggestions.isEmpty && calendarSuggestions.isEmpty {
            Text(organizerEmptyMessage)
                .foregroundStyle(.secondary)
        } else {
            if !reminderSuggestions.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Sugestões de tarefas")
                            .font(.headline)
                        Spacer()
                        Text("\(selectedReminderSuggestions.count) selecionada\(selectedReminderSuggestions.count == 1 ? "" : "s")")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(reminderSuggestions) { suggestion in
                        suggestionSelectionRow(
                            suggestion,
                            isSelected: selectedReminderSuggestionIDs.contains(suggestion.id),
                            isCalendar: false
                        ) {
                            toggleReminderSuggestion(suggestion.id)
                        }
                    }
                    Button("Revisar \(selectedReminderSuggestions.count) tarefa\(selectedReminderSuggestions.count == 1 ? "" : "s")", systemImage: "checklist") {
                        captureOrganizerSource()
                        pendingReminderBatch = AppleReminderBatchDraft(
                            reminders: AppleOrganizerSuggestionPolicy.reminderDrafts(
                                from: selectedReminderSuggestions, recordingID: recording.id
                            )
                        )
                    }
                    .disabled(selectedReminderSuggestions.isEmpty)
                }
            }

            if !calendarSuggestions.isEmpty {
                if !reminderSuggestions.isEmpty { Divider() }
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Sugestões de agenda")
                            .font(.headline)
                        Spacer()
                        Text("\(selectedCalendarSuggestions.count) selecionada\(selectedCalendarSuggestions.count == 1 ? "" : "s")")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(calendarSuggestions) { suggestion in
                        suggestionSelectionRow(
                            suggestion,
                            isSelected: selectedCalendarSuggestionIDs.contains(suggestion.id),
                            isCalendar: true
                        ) {
                            toggleCalendarSuggestion(suggestion.id)
                        }
                    }
                    Button("Revisar \(selectedCalendarSuggestions.count) no Calendário", systemImage: "calendar.badge.plus") {
                        beginCalendarReview()
                    }
                    .disabled(selectedCalendarSuggestions.isEmpty)
                }
            }

            Text("Nada é criado automaticamente. Você escolhe o que revisar e confirma cada criação nos apps da Apple.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        if latestAnalysis?.items.contains(where: { $0.organizer == nil && ["actionItem", "followUp", "decision"].contains($0.kind) }) == true {
            Text("Esta análise antiga não separa encontros de tarefas. Gere um novo resumo para obter sugestões de agenda verificáveis.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func suggestionSelectionRow(
        _ suggestion: AppleOrganizerSuggestion,
        isSelected: Bool,
        isCalendar: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(suggestion.title)
                        .foregroundStyle(.primary)
                    Text(suggestionMetadata(suggestion, isCalendar: isCalendar))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let quote = suggestion.evidenceQuote {
                        Text("“\(quote)”").font(.footnote).foregroundStyle(.secondary).lineLimit(4)
                    }
                    if let assignee = suggestion.assignee {
                        Text("Responsável mencionado: \(assignee)").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(isSelected ? "Desmarcar" : "Selecionar") \(suggestion.title)")
        .accessibilityValue(suggestionMetadata(suggestion, isCalendar: isCalendar))
    }

    private var organizerSuggestionSources: [AppleOrganizerSuggestionSource] {
        readingVersion.organizerSources
    }

    private var organizerEmptyMessage: String {
        if organizerSuggestionSources.contains(where: { $0.organizer?.intent == .task || $0.organizer?.intent == .event }) {
            return "As sugestões desta análise já foram encaminhadas ou estão reservadas para criação. Confira Lembretes ou Calendário antes de tentar novamente."
        }
        if organizerSuggestionSources.contains(where: { $0.organizer?.intent == MeetingOrganizerIntent.none && ($0.kind == .actionItem || $0.kind == .followUp) }) {
            return "Há ações nas anotações, mas não foi possível classificá-las com segurança como tarefa ou evento. Confira os itens e gere uma nova análise se necessário."
        }
        return "A análise local não encontrou tarefas ou compromissos a revisar nesta reunião."
    }

    private var suggestedOrganizerDefaultDate: Date {
        let calendar = Calendar.current
        let startOfTomorrow = calendar.date(
            byAdding: .day,
            value: 1,
            to: calendar.startOfDay(for: .now)
        ) ?? .now
        return calendar.date(byAdding: .hour, value: 9, to: startOfTomorrow) ?? startOfTomorrow
    }

    private var reminderSuggestions: [AppleOrganizerSuggestion] {
        AppleOrganizerSuggestionPolicy.reminderSuggestions(
            from: organizerSuggestionSources,
            defaultDate: suggestedOrganizerDefaultDate
        ).filter { !organizer.wasHandled(AppleOrganizerSuggestionPolicy.receiptKey(for: recording.id, suggestion: $0, intent: .task)) }
    }

    private var calendarSuggestions: [AppleOrganizerSuggestion] {
        AppleOrganizerSuggestionPolicy.calendarSuggestions(
            from: organizerSuggestionSources,
            defaultStartDate: suggestedOrganizerDefaultDate
        ).filter { !organizer.wasHandled(AppleOrganizerSuggestionPolicy.receiptKey(for: recording.id, suggestion: $0, intent: .event)) }
    }

    private var selectedReminderSuggestions: [AppleOrganizerSuggestion] {
        reminderSuggestions.filter { selectedReminderSuggestionIDs.contains($0.id) }
    }

    private var selectedCalendarSuggestions: [AppleOrganizerSuggestion] {
        calendarSuggestions.filter { selectedCalendarSuggestionIDs.contains($0.id) }
    }

    private func suggestionMetadata(
        _ suggestion: AppleOrganizerSuggestion,
        isCalendar: Bool
    ) -> String {
        if suggestion.usesSuggestedDate {
            return isCalendar
                ? "Definir horário no Calendário"
                : "Sem prazo confirmado · você pode criar sem prazo"
        }
        var style = Date.FormatStyle(date: .abbreviated, time: .shortened)
        if let identifier = suggestion.timeZoneIdentifier, let zone = TimeZone(identifier: identifier) {
            style.timeZone = zone
        }
        return suggestion.scheduledDate.formatted(style)
    }

    private func resetSuggestedActionSelections() {
        selectedReminderSuggestionIDs = Set(reminderSuggestions.map(\.id))
        selectedCalendarSuggestionIDs = Set(calendarSuggestions.map(\.id))
    }

    private func toggleReminderSuggestion(_ id: UUID) {
        if selectedReminderSuggestionIDs.contains(id) {
            selectedReminderSuggestionIDs.remove(id)
        } else {
            selectedReminderSuggestionIDs.insert(id)
        }
    }

    private func toggleCalendarSuggestion(_ id: UUID) {
        if selectedCalendarSuggestionIDs.contains(id) {
            selectedCalendarSuggestionIDs.remove(id)
        } else {
            selectedCalendarSuggestionIDs.insert(id)
        }
    }

    private func beginCalendarReview() {
        captureOrganizerSource()
        let drafts = AppleOrganizerSuggestionPolicy.calendarEventDrafts(
            from: selectedCalendarSuggestions, recordingID: recording.id
        )
        guard let first = drafts.first else { return }
        calendarReviewQueue = Array(drafts.dropFirst())
        pendingCalendarEvent = first
    }

    private func presentNextCalendarEventIfNeeded() {
        guard organizerSourceIsCurrent() else { calendarReviewQueue = []; return }
        guard pendingCalendarEvent == nil, !calendarReviewQueue.isEmpty else { return }
        pendingCalendarEvent = calendarReviewQueue.removeFirst()
    }

    private func captureOrganizerSource() {
        organizerSourceAnalysis = latestAnalysis
        organizerSourceTranscriptID = readingVersion.transcript?.id
        organizerSourceCloudEnabled = organizerCloudEnabled
    }

    private func organizerSourceIsCurrent() -> Bool {
        recording.modelContext === modelContext && !cloudMetadataSync.deletedRecordingIDs.contains(recording.id)
            && organizerSourceAnalysis != nil && latestAnalysis == organizerSourceAnalysis
            && readingVersion.transcript?.id == organizerSourceTranscriptID
            && organizerCloudEnabled == organizerSourceCloudEnabled
    }

    private func recoverAndResumeProcessing() async {
            _ = RecordingFileManager.reconcileAudioLocation(for: recording, in: modelContext)
            _ = RecordingFileManager.reconcileDuration(for: recording, in: modelContext)
            _ = processing.discardIncompleteDerivedData(for: recording, in: modelContext)
            processing.refreshFallbacks(for: recording, in: modelContext)
            processing.restoreInitialResultIfNeeded(for: recording, in: modelContext)
            resources.refresh()
            await capabilities.refresh(preferredLocale: analysisLocale ?? selectedTranscriptionLocale)
    }

    private var isPlayingAudio: Bool {
        if case .playing = playback.state { return true }
        return false
    }

    private var playbackDuration: TimeInterval {
        max(recording.duration, 0.1)
    }

    private var playbackRemaining: TimeInterval {
        PlaybackTimeline.remaining(position: playback.elapsed, duration: recording.duration)
    }

    private var recordingUsesSegments: Bool { recording.audioAsset?.format == "caf-segments" }

    private var audioDescriptor: AudioAssetDescriptor {
        AudioAssetDescriptor(
            url: recording.originalAudioURL,
            duration: recording.duration,
            format: recording.audioAsset?.format ?? "m4a"
        )
    }

    private var audioStatusTitle: String {
        guard recording.hasOriginalAudio else { return "Arquivo local indisponível" }
        return recordingUsesSegments ? "Segmentos de áudio preservados neste aparelho" : "Áudio preservado neste aparelho"
    }

    private func applySearchPlaybackPositionIfNeeded() {
        guard !didApplySearchPlaybackPosition,
              let playbackStartTime,
              recording.hasOriginalAudio else { return }
        playback.seek(to: playbackStartTime, audio: audioDescriptor)
        didApplySearchPlaybackPosition = true
    }

    private func saveTitle() {
        let title = editedTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard recording.modelContext === modelContext else { titleSaveError = RecordingDeletionError.deleted.localizedDescription; return }
        guard recording.title == titleBeforeEditing || recording.title == title else {
            titleSaveError = "O título mudou enquanto você editava. Seu rascunho foi mantido. Cancele e reabra para conferir a versão atual."
            return
        }
        let previous = recording.title
        recording.title = title
        do { try modelContext.save(); editingTitle = false }
        catch { recording.title = previous; titleSaveError = error.localizedDescription }
    }

    private func isExportDisabled(for format: MeetingExportFormat) -> Bool {
        switch format {
        case .originalAudio: !recording.hasOriginalAudio
        case .plainText: readingVersion.transcript == nil
        case .markdown, .json: false
        }
    }

    private func prepareExport(_ format: MeetingExportFormat) {
        guard !isPreparingExport else { return }
        isPreparingExport = true
        exportError = nil
        let snapshot = MeetingExportSnapshot.make(from: recording)
        Task {
            do {
                let url = try await MeetingExportBuilder().export(snapshot, as: format)
                sharedExport = SharedMeetingExport(url: url)
            } catch {
                exportError = error.localizedDescription
            }
            isPreparingExport = false
        }
    }

    private var results: [ProcessingResult] {
        let transcriptID = latestUsableTranscript?.id
        return recording.processingJobs.flatMap(\.results)
            .filter { result in
                if result.macTranscriptionData != nil {
                    return result.sourceTranscriptID == latestTranscript?.id
                }
                return transcriptID != nil && result.sourceTranscriptID == transcriptID
            }
            .sorted { $0.createdAt > $1.createdAt }
    }

    private var latestTranscript: Transcript? {
        recording.transcripts.max { $0.createdAt < $1.createdAt }
    }

    private var liveTranscriptEvidence: [TranscriptEvidence] {
        let names = Dictionary(uniqueKeysWithValues: recording.speakers.map {
            ($0.id, $0.displayName.isEmpty ? $0.localLabel : $0.displayName)
        })
        return processing.liveTranscriptSegments.map {
            TranscriptEvidence(
                startTime: $0.startTime,
                endTime: $0.endTime,
                text: $0.text,
                speakerName: $0.speakerID.flatMap { names[$0] }, speakerID: $0.speakerID
            )
        }
    }

    private var participantNames: [String] {
        recording.speakers.map {
            $0.displayName.isEmpty ? $0.localLabel : $0.displayName
        }
    }

    private var latestUsableTranscript: Transcript? {
        recording.transcripts
            .filter {
                TranscriptionQualityPolicy.isUsable(
                    text: $0.text,
                    segmentCount: $0.segments.count,
                    audioDuration: recording.duration
                )
            }
            .max { $0.createdAt < $1.createdAt }
    }

    private var isLatestTranscriptUsable: Bool {
        guard let transcript = latestTranscript else { return false }
        return TranscriptionQualityPolicy.isUsable(
            text: transcript.text,
            segmentCount: transcript.segments.count,
            audioDuration: recording.duration
        )
    }

    private var readingVersion: MeetingReadingVersion { MeetingVersionSelection.resolve(recording) }

    private var isChangingVersionDisabled: Bool {
        processing.isProcessingRecording(recording.id) || analysis.state == .analyzing
            || recording.processingJobs.contains { $0.state == .processing }
    }

    private var latestAnalysis: CloudMeetingAnalysis? { readingVersion.analysis }

    private var analysisLocale: Locale? {
        readingVersion.transcript.map { Locale(identifier: $0.languageIdentifier) }
    }

    private var recordingTranscriptionState: ProcessingCoordinator.TranscriptionState {
        if processing.isProcessingRecording(recording.id) {
            return processing.transcriptionState
        }
        if latestTranscript != nil { return .completed }
        if let job = recording.processingJobs.max(by: { $0.createdAt < $1.createdAt }) {
            if job.state == .waitingForResources, let reason = job.deferralReason { return .deferred(reason) }
            if job.state == .failed { return .failed(job.lastErrorMessage ?? "Processamento não concluído") }
        }
        return processing.transcriptionState == .transcribing ? .transcribing : .idle
    }

    @ViewBuilder private var transcriptionStatus: some View {
        if readingVersion.isMac {
            Text("Versão do Mac salva neste iPhone").font(.footnote).foregroundStyle(.secondary)
        } else if latestTranscript != nil && !isLatestTranscriptUsable {
            Label("Transcrição incompleta para esta reunião", systemImage: "exclamationmark.triangle")
                .font(.footnote)
                .foregroundStyle(.red)
            Text("Processe novamente antes de usar resumo, tarefas ou exportar resultados.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            processNowButton
        } else { switch recordingTranscriptionState {
        case .transcribing:
            if processing.liveRecordingID == recording.id {
                ProcessingStepStatusView(progress: processing.stepProgress, detail: processing.transcriptionProgressLabel)
            } else if latestTranscript != nil {
                Label("Transcrição salva nesta reunião", systemImage: "checkmark.circle")
            } else {
                Text("Outra reunião está em processamento. Esta aguarda sua vez e mantém o áudio salvo.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        case .completed:
            Label("Transcrição concluída", systemImage: "checkmark.circle")
        case .deferred(let reason):
            VStack(alignment: .leading, spacing: 8) {
                Label(reason.userMessage, systemImage: "pause.circle")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if latestTranscript == nil { processNowButton }
            }
        case .failed:
            if latestTranscript == nil { processNowButton }
        case .idle:
            if latestTranscript != nil {
                Label("Transcrição concluída", systemImage: "checkmark.circle")
            } else {
                processNowButton
            }
        }
        }
    }

    private var processNowButton: some View {
        Button("Processar agora") {
            Task {
                let activeCapture = recordingEngine.isCapturing || RecordingRecoveryManager.hasActiveCapture
                guard RecordingPriorityPolicy.allowsProcessing(activeCapture: activeCapture) else {
                    processingDeferredForCapture = true
                    return
                }
                processingDeferredForCapture = false
                resources.refresh()
                if !(await TranscriptionBackgroundTaskManager.shared.submitUserInitiated(
                    recordingID: recording.id
                )) {
                    let profile = ProcessingProfile(rawValue: profileRaw) ?? .balanced
                    await processing.processNow(
                        recording: recording,
                        in: modelContext,
                        profile: profile,
                        resources: resources.processingSnapshot,
                        locale: selectedTranscriptionLocale
                    )
                }
            }
        }
        .disabled(processing.transcriptionState == .transcribing)
    }

    @ViewBuilder private var analysisStatus: some View {
        if !isLatestTranscriptUsable {
            Label("Resumo e tarefas indisponíveis até concluir uma transcrição válida.", systemImage: "exclamationmark.triangle")
                .font(.footnote)
                .foregroundStyle(.secondary)
        } else { switch analysis.state {
        case .analyzing:
            Label("Gerando anotações neste iPhone", systemImage: "brain")
                .font(.footnote)
        case .completed:
            Label("Anotações locais concluídas", systemImage: "checkmark.circle")
                .font(.footnote)
            analyzeButton
        case .failed(let message):
            Text(message).font(.footnote).foregroundStyle(.red)
            analyzeButton
        case .idle:
            analyzeButton
        }
        }
    }

    private var analyzeButton: some View {
        Button("Gerar resumo e tarefas") {
            Task {
                let profile = ProcessingProfile(rawValue: profileRaw) ?? .balanced
                await analysis.analyze(recording: recording, in: modelContext, profile: profile)
            }
        }
        .disabled(!isLatestTranscriptUsable)
    }

    private var selectedTranscriptionLocale: Locale? {
        transcriptionLocaleIdentifier == "automatic"
            ? nil
            : Locale(identifier: transcriptionLocaleIdentifier)
    }

    private func jobStatusTitle(_ job: ProcessingJob) -> String {
        switch job.state {
        case .waitingForMac:
            job.claimedByDeviceID != nil && (job.claimExpiresAt ?? .distantPast) > Date()
                ? "Processamento assumido pelo Mac" : "Aguardando Mac"
        case .waitingForManual: "Aguardando início manual"
        case .waitingForResources: job.deferralReason?.userMessage ?? "Aguardando recursos do iPhone"
        case .queued: "Disponível para processamento no iPhone"
        case .processing: "Processando localmente"
        case .completed: "Processamento concluído"
        case .failed: "Processamento não concluído"
        }
    }

    private func resultTitle(_ result: ProcessingResult) -> String {
        if result.macTranscriptionData != nil { return "Transcrição do Mac" }
        return result.kind == .initial ? "Resultado inicial" : "Resultado refinado"
    }

    private func resultMetadata(_ result: ProcessingResult) -> String {
        var details = [result.macTranscriptionData == nil ? "Neste iPhone" : "Processado no Mac", result.profile.title]
        if let engine = result.transcriptionEngineVersion, !engine.isEmpty {
            details.append(engine)
        }
        return details.joined(separator: " · ")
    }
}

/// Barra de progresso sem `ProgressView`. A tela de transcrição já usa esta
/// implementação porque ela não depende do controle nativo que apresentou
/// instabilidade durante o processamento local no aparelho.
struct PrometheusProgressBar: View {
    let progress: Double
    var accessibilityLabel = "Progresso"
    private var safeProgress: Double { progress.isFinite ? min(max(progress, 0), 1) : 0 }

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.18))
                Capsule().fill(Color.accentColor)
                    .frame(width: geometry.size.width * safeProgress)
            }
        }
        .frame(height: 7)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue("\(Int(safeProgress * 100)) por cento")
    }
}

private struct SharedMeetingExport: Identifiable {
    let url: URL
    var id: URL { url }
}

struct MeetingExportShareSheet: UIViewControllerRepresentable {
    let fileURL: URL
    let subject: String

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [fileURL], applicationActivities: nil)
        controller.setValue(subject, forKey: "subject")
        return controller
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

struct SettingsView: View {
    @AppStorage("processingProfile") private var profileRaw = ProcessingProfile.balanced.rawValue
    @AppStorage("processingPreference") private var preferenceRaw = ProcessingPreference.iPhoneFirst.rawValue
    @AppStorage("processingSchedule") private var scheduleRaw = ProcessingSchedule.automatic.rawValue
    @AppStorage("deferBelowTwentyPercent") private var deferBelowTwentyPercent = true
    @AppStorage("transcriptionLocale") private var transcriptionLocaleIdentifier = "pt-BR"
    @AppStorage("useSpeechAnalyzer") private var useSpeechAnalyzer = false
    @AppStorage("cloudSyncEnabled") private var cloudSyncEnabled = true
    @Environment(CloudRecordingSyncCoordinator.self) private var cloudSync
    @State private var capabilities = DeviceCapabilityService()
    @State private var resources = ResourceMonitor()

    var body: some View {
        NavigationStack {
            Form {
                AnalysisPreferencesSection()
                Section("Processamento local") {
                    Picker("Perfil", selection: $profileRaw) { ForEach(ProcessingProfile.allCases) { Text($0.title).tag($0.rawValue) } }
                    Text((ProcessingProfile(rawValue: profileRaw) ?? .balanced).detail).font(.footnote).foregroundStyle(.secondary)
                    Picker("Quando processar", selection: $scheduleRaw) { ForEach(ProcessingSchedule.allCases) { Text($0.title).tag($0.rawValue) } }
                    Toggle("Adiar abaixo de 20% de bateria", isOn: $deferBelowTwentyPercent)
                    Text("O processamento automático respeita bateria, Modo Pouca Energia, temperatura e a condição de carregamento escolhida. A gravação nunca é interrompida por essa política.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("Status de processamento") {
                    LabeledContent("Energia", value: resources.isOnExternalPower ? "Carregando" : "Bateria")
                    LabeledContent("Wi‑Fi", value: resources.isOnWiFi ? "Conectado" : "Indisponível")
                    if resources.batteryLevel >= 0 {
                        LabeledContent("Bateria", value: "\(Int(resources.batteryLevel * 100))%")
                    }
                }
                Section("Idioma da transcrição") {
                    if capabilities.supportsSpeechTranscriber {
                        Picker("Idioma", selection: $transcriptionLocaleIdentifier) {
                            Text("Idioma do iPhone").tag("automatic")
                            Text("Português (Brasil)").tag("pt-BR")
                            ForEach(capabilities.supportedSpeechLocales.filter {
                                $0.identifier(.bcp47).caseInsensitiveCompare("pt-BR") != .orderedSame
                            }, id: \.identifier) { locale in
                                Text(locale.localizedString(forIdentifier: locale.identifier) ?? locale.identifier)
                                    .tag(locale.identifier)
                            }
                        }
                        Text("O Prometheus prepara automaticamente os recursos locais do idioma escolhido, quando disponíveis.")
                            .font(.footnote).foregroundStyle(.secondary)
                        Toggle("Usar SpeechAnalyzer experimental", isOn: $useSpeechAnalyzer)
                        Text("Desativado por padrão. Em caso de falha, o app usa SFSpeechRecognizer local.")
                            .font(.footnote).foregroundStyle(.secondary)
                        if let locale = capabilities.resolvedSpeechLocaleIdentifier {
                            LabeledContent("Recursos de \(locale)", value: capabilities.speechAssetStatus.userMessage)
                                .font(.footnote)
                        }
                        if let progress = capabilities.speechAssetDownloadProgress {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text("Baixando recursos locais")
                                    Spacer()
                                    Text("\(Int(progress * 100))%")
                                        .monospacedDigit()
                                        .foregroundStyle(.secondary)
                                }
                                .font(.footnote)
                                PrometheusProgressBar(
                                    progress: progress,
                                    accessibilityLabel: "Download dos recursos locais"
                                )
                            }
                        }
                        if let error = capabilities.speechAssetPreparationError {
                            Text("Não foi possível preparar o idioma: \(error)")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Label("Transcrição Apple indisponível", systemImage: "exclamationmark.triangle")
                        Text("Gravação e biblioteca continuam funcionando offline.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Section("Inteligência local") {
                    Label(capabilities.intelligenceStatus.userMessage, systemImage: "brain.head.profile")
                        .font(.footnote)
                    if capabilities.supportsAppleIntelligence,
                       let contextSize = capabilities.foundationModelContextSize {
                        LabeledContent("Capacidade do modelo", value: "\(contextSize) tokens")
                            .font(.footnote)
                    }
                    Text("Quando estiver disponível para o idioma da reunião, o resumo, decisões e tarefas são gerados no iPhone a partir de uma transcrição já salva.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section("Processamento no Mac") {
                    Picker("Estratégia", selection: $preferenceRaw) { ForEach(ProcessingPreference.allCases) { Text($0.title).tag($0.rawValue) } }
                    Text("Ao preferir Mac, a transcrição aguarda até 30 minutos antes do fallback no iPhone. Com iCloud ativo e o app aberto no Mac, o áudio original também pode receber uma versão refinada com resumo e falantes. Seu resultado inicial e a versão escolhida continuam preservados.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("iCloud") {
                    Toggle("Sincronizar automaticamente", isOn: $cloudSyncEnabled)
                    Text("Envia uma cópia privada pelo iCloud da reunião e do áudio original para seus dispositivos. A biblioteca deste iPhone continua disponível mesmo sem conexão.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if let message = cloudSync.latestStatusMessage {
                        Label(message, systemImage: "checkmark.icloud")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    if let error = cloudSync.latestErrorMessage {
                        Label("A cópia será tentada novamente: \(error)", systemImage: "icloud.slash")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                Section("Siri e Atalhos") {
                    ShortcutsLink()
                    SiriTipView(intent: StartRecordingAppIntent())
                    Text("Inicie, pause ou retome a mesma gravação. As ações abrem o app e exigem autenticação; reuniões e transcrições não são publicadas na busca do sistema.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("Apps Apple") {
                    NavigationLink { AppleAppsPermissionsView() } label: {
                        Label("Calendário e Lembretes", systemImage: "calendar.badge.plus")
                    }
                }
                Section("Privacidade") {
                    Label("Sem backend próprio", systemImage: "lock.shield")
                    Text("Quando o iCloud estiver ativado, uma cópia privada permite continuar o processamento em outro dispositivo Apple. Sem iCloud, tudo permanece neste aparelho.").font(.footnote).foregroundStyle(.secondary)
                    NavigationLink("Central de privacidade") { PrivacyCenterView() }
                }
            }
            .navigationTitle("Ajustes")
            .task(id: transcriptionLocaleIdentifier) {
                let locale = transcriptionLocaleIdentifier == "automatic"
                    ? nil
                    : Locale(identifier: transcriptionLocaleIdentifier)
                resources.refresh()
                await capabilities.prepareSpeechAssets(preferredLocale: locale)
            }
        }
    }
}

struct SearchView: View {
    @Query(sort: \Recording.createdAt, order: .reverse) private var recordings: [Recording]
    @State private var query = ""

    var body: some View {
        NavigationStack {
            Group {
                if query.isEmpty {
                    ContentUnavailableView("Busque suas reuniões", systemImage: "magnifyingglass", description: Text("Título, notas e transcrições locais aparecerão aqui."))
                } else if results.isEmpty {
                    ContentUnavailableView.search(text: query)
                } else {
                    List(results) { recording in
                        NavigationLink {
                            MeetingDetailView(
                                recording: recording.recording,
                                playbackStartTime: recording.match.sourceTimestamp
                            )
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(searchSourceLabel(for: recording.match))
                                        .font(.caption)
                                        .fontWeight(.semibold)
                                        .foregroundStyle(.tint)
                                    Spacer()
                                    Text(recording.recording.createdAt.formatted(date: .abbreviated, time: .omitted))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Text(recording.recording.title).font(.headline)
                                Text(recording.match.excerpt)
                                    .lineLimit(2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Buscar")
            .searchable(text: $query, prompt: "Reuniões, notas e transcrições")
            .navigationDestination(for: Recording.self) { MeetingDetailView(recording: $0) }
        }
    }

    private var results: [SearchResult] {
        recordings.compactMap { recording in
            guard let match = MeetingSearchPolicy.firstMatch(
                in: MeetingVersionSelection.resolve(recording).searchSnapshot(title: recording.title, notes: recording.notes),
                query: query
            ) else { return nil }
            return SearchResult(recording: recording, match: match)
        }
    }

    private func searchSourceLabel(for match: MeetingSearchMatch) -> String {
        if match.source == .transcript, let timestamp = match.sourceTimestamp {
            return "\(match.source.title) · \(timeString(timestamp))"
        }
        return match.source.title
    }

    private struct SearchResult: Identifiable {
        let recording: Recording
        let match: MeetingSearchMatch

        var id: UUID { recording.id }
    }
}

struct PrivacyCenterView: View {
    @Query private var recordings: [Recording]

    var body: some View {
        List {
            Section("Neste iPhone") {
                LabeledContent("Gravações", value: ByteCountFormatter.string(fromByteCount: RecordingFileManager.storageUsage(), countStyle: .file))
                LabeledContent("Reuniões", value: "\(recordings.count)")
                LabeledContent("Transcrições", value: "\(recordings.flatMap(\.transcripts).count)")
                LabeledContent(
                    "Cópias temporárias",
                    value: ByteCountFormatter.string(
                        fromByteCount: temporaryExportStorageUsage,
                        countStyle: .file
                    )
                )
                LabeledContent("Backups temporários", value: ByteCountFormatter.string(
                    fromByteCount: (try? LibraryBackupBuilder.defaultRoot()).map { LibraryBackupBuilder.storageUsage(root: $0) } ?? 0,
                    countStyle: .file))
            }
            Section("Portabilidade") {
                NavigationLink("Exportar biblioteca em ZIP") { PhoneLibraryBackupView() }
                NavigationLink("Verificar backup salvo") { PhoneLibraryBackupInspectionView() }
                NavigationLink("Restaurar backup completo") { PhoneLibraryRestoreView() }
            }
            Section("Fluxo de dados") {
                Label("Biblioteca local neste iPhone", systemImage: "iphone")
                Label("Cópia privada no iCloud quando ativada", systemImage: "icloud")
                Label("Lembretes e Calendário somente com sua confirmação", systemImage: "checklist")
                Label("IA externa desativada", systemImage: "lock")
                Label("Webhooks desativados", systemImage: "arrow.up.right.circle")
            }
            Section {
                Text("Com a sincronização iCloud ativada, o Prometheus envia uma cópia privada da reunião e do áudio original para seus dispositivos Apple. Fora isso, uma cópia só sai do iPhone se você escolher um destino na tela de compartilhamento. As cópias temporárias ficam neste iPhone e são limpas na próxima abertura ou exportação após 24 horas.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Dados e privacidade")
    }

    private var temporaryExportStorageUsage: Int64 {
        guard let root = try? MeetingExportMaintenance.defaultExportsRoot() else { return 0 }
        return MeetingExportMaintenance.storageUsage(in: root)
    }
}

nonisolated func timeString(_ interval: TimeInterval) -> String {
    let total = max(0, Int(interval))
    if total >= 3_600 { return String(format: "%d:%02d:%02d", total / 3_600, (total % 3_600) / 60, total % 60) }
    return String(format: "%02d:%02d", total / 60, total % 60)
}
