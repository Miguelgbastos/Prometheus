import AVFoundation
import SwiftData
import SwiftUI
import UIKit

struct RecordView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @Environment(RecordingEngine.self) private var engine
    @State private var title = ""
    @State private var pendingDraft: RecordingDraft?
    @State private var showingRecovery = false
    @State private var saveError: String?
    @Environment(ProcessingCoordinator.self) private var processing
    @AppStorage("processingProfile") private var profileRaw = ProcessingProfile.balanced.rawValue
    @AppStorage("processingPreference") private var preferenceRaw = ProcessingPreference.iPhoneFirst.rawValue
    @AppStorage("processingSchedule") private var scheduleRaw = ProcessingSchedule.automatic.rawValue
    @AppStorage("deferBelowTwentyPercent") private var deferBelowTwentyPercent = true
    @AppStorage("transcriptionLocale") private var transcriptionLocaleIdentifier = "pt-BR"
    @AppStorage("expectedSpeakerCount") private var expectedSpeakerCount = 0
    @State private var resources = ResourceMonitor()

    var body: some View {
        NavigationStack {
            VStack(spacing: 28) {
                Spacer()
                Image(systemName: icon)
                    .font(.system(size: 84))
                    .foregroundStyle(color)
                    .accessibilityHidden(true)
                Text(timeString(engine.elapsed))
                    .font(.system(size: 52, weight: .medium, design: .rounded))
                    .monospacedDigit()
                Text(statusText).foregroundStyle(.secondary)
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
                Spacer()
                HStack(spacing: 24) {
                    if isRecordingOrPaused {
                        Button(engine.state == .recording ? "Pausar" : "Retomar") { engine.state == .recording ? engine.pause() : engine.resume() }
                            .buttonStyle(.bordered)
                        Button("Parar", role: .destructive) { stopAndSave() }
                            .buttonStyle(.borderedProminent)
                    } else {
                        if engine.recoverableDraft != nil {
                            Button("Resolver gravação recuperada") {
                                showingRecovery = true
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.large)
                        } else {
                            Button("Iniciar gravação") { Task { await engine.start() } }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.large)
                        }
                    }
                }
                .padding(.bottom, 28)
            }
            .navigationTitle("Gravar")
            .task {
                engine.recoverAfterLaunch()
                showingRecovery = engine.recoverableDraft != nil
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
    private var icon: String { isRecordingOrPaused ? "waveform.circle.fill" : "record.circle" }
    private var color: Color { isRecordingOrPaused ? .red : .accentColor }
    private var statusText: String {
        switch engine.state { case .recording: "Gravando localmente"; case .paused: "Gravação pausada"; case .interrupted: "Interrompida com segurança"; case .requestingPermission: "Solicitando microfone"; default: "Áudio fica somente neste iPhone" }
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
            _ = existing
            return
        }

        let recording = Recording(
            title: title,
            createdAt: pendingDraft.createdAt,
            duration: pendingDraft.duration,
            originalAudioPath: originalAudioPath,
            captureSessionID: pendingDraft.sessionID
        )
        let asset = RecordingFileManager.makeAsset(for: pendingDraft)
        recording.expectedSpeakerCount = expectedSpeakerCount == 0
            ? nil
            : expectedSpeakerCount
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
        }
        self.pendingDraft = nil
        saveError = nil
    }

    private func discardDraft() {
        if let pendingDraft { engine.discard(pendingDraft) }
        pendingDraft = nil
    }

    private func restoreDraft() {
        guard let draft = engine.recoverableDraft else { return }
        pendingDraft = draft
        title = "Gravação recuperada de \(draft.createdAt.formatted(date: .abbreviated, time: .shortened))"
        saveDraft()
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
    @Query(sort: \Recording.createdAt, order: .reverse) private var recordings: [Recording]
    @State private var recordingPendingDeletion: Recording?
    @State private var searchText = ""

    var body: some View {
        NavigationStack {
            Group {
                if filteredRecordings.isEmpty {
                    ContentUnavailableView("Nenhuma reunião", systemImage: "waveform", description: Text("Suas gravações locais aparecerão aqui."))
                } else {
                    List(filteredRecordings) { recording in
                        NavigationLink(value: recording) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(recording.title).font(.headline)
                                Text("\(recording.createdAt.formatted(date: .abbreviated, time: .shortened)) · \(timeString(recording.duration))")
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                        .swipeActions {
                            Button("Excluir", role: .destructive) { recordingPendingDeletion = recording }
                        }
                    }
                }
            }
            .navigationTitle("Biblioteca")
            .searchable(text: $searchText, prompt: "Buscar reuniões")
            .navigationDestination(for: Recording.self) { MeetingDetailView(recording: $0) }
            .confirmationDialog("Excluir esta reunião?", isPresented: Binding(get: { recordingPendingDeletion != nil }, set: { if !$0 { recordingPendingDeletion = nil } }), titleVisibility: .visible) {
                Button("Excluir reunião e áudio", role: .destructive) { deletePendingRecording() }
            } message: {
                Text("O áudio original será removido deste aparelho e não poderá ser recuperado.")
            }
        }
        .task {
            for recording in recordings {
                _ = RecordingFileManager.reconcileAudioLocation(for: recording, in: modelContext)
                _ = RecordingFileManager.reconcileDuration(for: recording, in: modelContext)
            }
        }
    }

    private var filteredRecordings: [Recording] {
        guard !searchText.isEmpty else { return recordings }
        return recordings.filter { $0.title.localizedStandardContains(searchText) || $0.notes.localizedStandardContains(searchText) }
    }

    private func deletePendingRecording() {
        guard let recording = recordingPendingDeletion else { return }
        let url = recording.originalAudioURL
        if FileManager.default.fileExists(atPath: url.path) { try? FileManager.default.removeItem(at: url) }
        modelContext.delete(recording)
        try? modelContext.save()
        recordingPendingDeletion = nil
    }
}

struct MeetingDetailView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @Environment(ProcessingCoordinator.self) private var processing
    @Environment(RecordingEngine.self) private var recordingEngine
    let recording: Recording
    @AppStorage("processingProfile") private var profileRaw = ProcessingProfile.balanced.rawValue
    @AppStorage("processingPreference") private var preferenceRaw = ProcessingPreference.iPhoneFirst.rawValue
    @AppStorage("transcriptionLocale") private var transcriptionLocaleIdentifier = "pt-BR"
    @State private var playback = AudioPlaybackEngine()
    @State private var analysis = MeetingAnalysisCoordinator()
    @State private var capabilities = DeviceCapabilityService()
    @State private var resources = ResourceMonitor()
    @State private var editingTitle = false
    @State private var editedTitle = ""
    @State private var isPreparingExport = false
    @State private var exportError: String?
    @State private var sharedExport: SharedMeetingExport?
    @State private var processingDeferredForCapture = false

    var body: some View {
        List {
            Section("Áudio original") {
                Label(audioStatusTitle, systemImage: recording.hasOriginalAudio ? "lock.fill" : "exclamationmark.triangle")
                Text("\(timeString(recording.duration)) · criado em \(recording.createdAt.formatted(date: .abbreviated, time: .shortened))")
                if recording.hasOriginalAudio {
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
                                    .frame(width: 60, height: 60)
                                    .background(Color.accentColor, in: Circle())
                                    .foregroundStyle(.white)
                            }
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
                if case .failed(let error) = playback.state { Text(error).font(.caption).foregroundStyle(.red) }
            }
            Section("Processamento") {
                if recording.processingJobs.isEmpty { Text("Ainda não há resultados. O áudio não é enviado para nenhum serviço.") }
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
            Section("Transcrição local") {
                if capabilities.supportsSpeechTranscriber {
                    transcriptionStatus
                } else {
                    Label("Transcrição Apple indisponível neste dispositivo", systemImage: "exclamationmark.triangle")
                    Text("A gravação, biblioteca e reprodução continuam locais. Instale os assets de idioma compatíveis ou use um aparelho compatível para transcrever.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if case .failed(let message) = processing.transcriptionState {
                    Text(message).font(.footnote).foregroundStyle(.red)
                } else if let message = recording.processingJobs
                    .filter({ $0.state == .failed })
                    .compactMap(\.lastErrorMessage)
                    .last {
                    Text(message).font(.footnote).foregroundStyle(.red)
                }
                if processingDeferredForCapture {
                    Text("A transcrição será iniciada depois que a gravação atual terminar.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            Section("Transcrição") {
                if let transcript = latestTranscript {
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
            Section("Falantes") {
                if recording.speakers.isEmpty {
                    Text("Adicione os nomes das pessoas presentes nesta reunião.")
                        .foregroundStyle(.secondary)
                } else {
                    Text(recording.speakers.map { $0.displayName.isEmpty ? $0.localLabel : $0.displayName }.joined(separator: ", "))
                        .foregroundStyle(.secondary)
                }
                NavigationLink("Gerenciar falantes") {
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
                            if !result.summary.isEmpty { Text(result.summary).font(.subheadline) }
                            if !result.transcript.isEmpty { Text(result.transcript).font(.body) }
                        }
                    }
                }
            }
            Section("Anotações locais") {
                if capabilities.supportsAppleIntelligence {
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
                        let items = latestAnalysis.items.filter { $0.kind == kind }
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
            Section("Notas") { TextEditor(text: Bindable(recording).notes).frame(minHeight: 120) }
        }
        .navigationTitle(recording.title)
        .toolbar {
            Button("Editar") {
                editedTitle = recording.title
                editingTitle = true
            }
        }
        .onDisappear { playback.stop() }
        .task {
            await recoverAndResumeProcessing()
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            Task {
                await recoverAndResumeProcessing()
            }
        }
        .sheet(isPresented: $editingTitle) {
            NavigationStack {
                Form { TextField("Título da reunião", text: $editedTitle) }
                    .navigationTitle("Editar reunião")
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { editingTitle = false } }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Salvar") { saveTitle() }
                                .disabled(editedTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
            }
        }
        .sheet(item: $sharedExport) { export in
            MeetingExportShareSheet(fileURL: export.url, subject: recording.title)
        }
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
        return recordingUsesSegments ? "Segmentos de áudio preservados neste iPhone" : "Áudio preservado neste iPhone"
    }

    private func saveTitle() {
        recording.title = editedTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        try? modelContext.save()
        editingTitle = false
    }

    private func isExportDisabled(for format: MeetingExportFormat) -> Bool {
        switch format {
        case .originalAudio: !recording.hasOriginalAudio
        case .plainText: latestTranscript == nil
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
        guard let transcriptID = latestUsableTranscript?.id else { return [] }
        return recording.processingJobs.flatMap(\.results)
            .filter { $0.sourceTranscriptID == transcriptID }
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
                speakerName: $0.speakerID.flatMap { names[$0] }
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

    private var latestAnalysis: MeetingAnalysis? {
        guard let transcriptID = latestUsableTranscript?.id else { return nil }
        return recording.analyses
            .filter { $0.sourceTranscriptID == transcriptID }
            .max { $0.createdAt < $1.createdAt }
    }

    private var analysisLocale: Locale? {
        latestTranscript.map { Locale(identifier: $0.languageIdentifier) }
    }

    @ViewBuilder private var transcriptionStatus: some View {
        if latestTranscript != nil && !isLatestTranscriptUsable {
            Label("Transcrição incompleta para esta reunião", systemImage: "exclamationmark.triangle")
                .font(.footnote)
                .foregroundStyle(.red)
            Text("Processe novamente antes de usar resumo, tarefas ou exportar resultados.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            processNowButton
        } else { switch processing.transcriptionState {
        case .transcribing:
            VStack(alignment: .leading, spacing: 6) {
                PrometheusProgressBar(
                    progress: processing.transcriptionProgress,
                    accessibilityLabel: "Progresso da transcrição"
                )
                Label(processing.transcriptionProgressLabel, systemImage: "waveform")
                    .font(.footnote)
                Text("A barra acompanha o tempo de áudio já analisado e continua em segundo plano quando o sistema permitir.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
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
        case .waitingForMac: "Aguardando Mac"
        case .waitingForManual: "Aguardando início manual"
        case .waitingForResources: job.deferralReason?.userMessage ?? "Aguardando recursos do iPhone"
        case .queued: "Disponível para processamento no iPhone"
        case .processing: "Processando localmente"
        case .completed: "Processamento concluído"
        case .failed: "Processamento não concluído"
        }
    }

    private func resultTitle(_ result: ProcessingResult) -> String {
        result.kind == .initial ? "Resultado inicial" : "Resultado refinado"
    }

    private func resultMetadata(_ result: ProcessingResult) -> String {
        var details = ["Neste iPhone", result.profile.title]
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

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.18))
                Capsule().fill(Color.accentColor)
                    .frame(width: geometry.size.width * min(max(progress, 0), 1))
            }
        }
        .frame(height: 7)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue("\(Int(progress * 100)) por cento")
    }
}

private struct SharedMeetingExport: Identifiable {
    let url: URL
    var id: URL { url }
}

private struct MeetingExportShareSheet: UIViewControllerRepresentable {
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
    @AppStorage("expectedSpeakerCount") private var expectedSpeakerCount = 0
    @State private var capabilities = DeviceCapabilityService()
    @State private var resources = ResourceMonitor()

    var body: some View {
        NavigationStack {
            Form {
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
                Section("Falantes") {
                    Picker("Quantidade esperada", selection: $expectedSpeakerCount) {
                        Text("Automático").tag(0)
                        ForEach(1...8, id: \.self) { count in
                            Text("\(count)").tag(count)
                        }
                    }
                    Text("O modo automático é recomendado. Esta preferência é aplicada às novas reuniões.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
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
                Section("Futuro processamento no Mac") {
                    Picker("Estratégia", selection: $preferenceRaw) { ForEach(ProcessingPreference.allCases) { Text($0.title).tag($0.rawValue) } }
                    Text("Ao preferir Mac, um trabalho aguardará até 30 minutos antes de poder usar o iPhone. A sincronização entre dispositivos ainda não está implementada neste MVP.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("Privacidade") {
                    Label("Nenhum backend configurado", systemImage: "lock.shield")
                    Text("Gravações e dados da biblioteca permanecem neste aparelho.").font(.footnote).foregroundStyle(.secondary)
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
                        NavigationLink(value: recording) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(recording.title).font(.headline)
                                if !recording.notes.isEmpty { Text(recording.notes).lineLimit(1).foregroundStyle(.secondary) }
                                Text(recording.createdAt.formatted(date: .abbreviated, time: .omitted)).font(.caption).foregroundStyle(.secondary)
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

    private var results: [Recording] {
        recordings.filter { recording in
            recording.title.localizedStandardContains(query)
                || recording.notes.localizedStandardContains(query)
                || recording.transcripts.contains { $0.text.localizedStandardContains(query) }
                || recording.analyses.contains { $0.summary.localizedStandardContains(query) }
        }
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
            }
            Section("Fluxo de dados") {
                Label("Conteúdo permanece neste iPhone", systemImage: "iphone")
                Label("iCloud não configurado neste MVP", systemImage: "icloud.slash")
                Label("IA externa desativada", systemImage: "lock")
                Label("Webhooks desativados", systemImage: "arrow.up.right.circle")
            }
            Section {
                Text("Exportação e apagamento total serão apresentados somente quando tiverem uma confirmação explícita e uma rotina de verificação de arquivos.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Dados e privacidade")
    }
}

nonisolated func timeString(_ interval: TimeInterval) -> String {
    let total = max(0, Int(interval))
    if total >= 3_600 { return String(format: "%d:%02d:%02d", total / 3_600, (total % 3_600) / 60, total % 60) }
    return String(format: "%02d:%02d", total / 60, total % 60)
}
