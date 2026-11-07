import AppKit
import SwiftUI

struct CloudLibraryView: View {
    @Bindable var library: CloudLibraryViewModel
    @Bindable var recording: MacRecordingController
    @State private var showingRecorder = false
    @State private var showingAudioImport = false
    @State private var showingCaptureRecovery = false
    @State private var selection: UUID?
    @State private var searchText = ""
    @State private var playback = MacAudioPlaybackController()
    @Bindable var transcription: MacTranscriptionCoordinator
    @Bindable var automatic: MacAutomaticProcessingCoordinator
    @State private var diarization = MacDiarizationCoordinator()
    @State private var deletionPresentation: RecordingDeletionPresentation?
    @State private var searchIndex = MacLibrarySearchIndex()
    @State private var searchNavigation: MacSearchNavigation?

    private func searchMatch(for recording: MacCloudRecording) -> MacSearchMatch? {
        let checkpoint = transcription.checkpoints[recording.id]
        let local: MacSearchDocument?
        if let checkpoint, checkpoint.isComplete, checkpoint.matches(recording.envelope) {
            local = .init(audio: checkpoint.sourceAudio, transcript: checkpoint.transcript, analysis: checkpoint.analysis)
        } else { local = searchIndex.documents[recording.id] }
        return MacSearchPolicy.match(searchText, envelope: library.presentationEnvelope(for: recording.envelope),
            local: local, refinement: library.refinement(for: recording.id))
    }

    private var visibleRecordings: [MacCloudRecording] {
        let term = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return library.recordings }
        return library.recordings.filter { searchMatch(for: $0) != nil }
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                SwiftUI.Section {
                    ForEach(visibleRecordings) { recording in
                        VStack(alignment: .leading, spacing: 6) {
                            RecordingRow(recording: recording, title: library.presentationEnvelope(for: recording.envelope).title)
                            if let match = searchMatch(for: recording) {
                                Text("\(match.field)\(match.timestamp.map { " · " + formattedDuration($0) } ?? "")")
                                    .font(.caption).foregroundStyle(.secondary)
                                Text(match.snippet).font(.caption).lineLimit(3)
                                Button("Abrir ocorrência") {
                                    selection = recording.id
                                    searchNavigation = .init(recordingID: recording.id, match: match)
                                }.buttonStyle(.borderless)
                                    .accessibilityIdentifier("mac.search.open.\(recording.id)")
                            }
                        }.accessibilityElement(children: .contain).tag(recording.id)
                            .contextMenu {
                                Button("Excluir gravação", role: .destructive) {
                                    requestDeletion(id: recording.id)
                                }
                                .disabled(library.deletingRecordingIDs.contains(recording.id))
                            }
                    }
                } header: {
                    HStack {
                        Text("Biblioteca")
                        Spacer()
                        Text("\(visibleRecordings.count)").monospacedDigit()
                    }
                }
            }
            .listStyle(.sidebar)
            .onDeleteCommand { if let selection { requestDeletion(id: selection) } }
            .navigationSplitViewColumnWidth(min: 260, ideal: 300, max: 360)
            .searchable(text: $searchText, placement: .sidebar, prompt: "Buscar reuniões")
            .onSubmit(of: .search) { openSearchOccurrence() }
            .overlay {
                if library.recordings.isEmpty && !library.isRefreshing {
                    if library.syncWarning != nil {
                        ContentUnavailableView("iCloud indisponível", systemImage: "icloud.slash",
                            description: Text("Conecte-se ao iCloud para baixar sua biblioteca pela primeira vez."))
                    } else {
                        ContentUnavailableView("Sua biblioteca", systemImage: "waveform",
                            description: Text("Grave neste Mac ou receba reuniões do iPhone pelo iCloud."))
                    }
                } else if visibleRecordings.isEmpty && searchIndex.isLoading {
                    ProgressView("Consultando transcrições locais…")
                } else if visibleRecordings.isEmpty {
                    ContentUnavailableView.search(text: searchText)
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 0) {
                    RecordingStartButton(label: recording.hasSession ? "Mostrar gravação em andamento" : "Iniciar gravação",
                        busy: recording.state == .requestingPermission || recording.state == .saving) {
                        showingRecorder = true
                        if !recording.hasSession { Task { await recording.start() } }
                    }
                    .disabled(!library.isCaptureLibraryReady)
                    .help(recording.hasSession ? "Voltar à gravação em andamento" : "Iniciar gravação (⌘N)")
                    .keyboardShortcut("n", modifiers: .command)
                    .accessibilityIdentifier("mac.showRecorder")
                    .padding(.top, 12)
                    Text(recording.hasSession ? recording.sessionMode.title : recording.captureMode.title)
                        .font(.caption).foregroundStyle(.secondary).padding(.top, 8)
                HStack(spacing: 8) {
                    if !library.syncEnabled {
                        Image(systemName: "icloud.slash")
                        Text("Sincronização pausada neste Mac")
                    } else if library.isRefreshing {
                        ProgressView().controlSize(.small)
                        Text("Sincronizando…")
                    } else if automatic.activeRecordingID != nil {
                        ProgressView().controlSize(.small)
                        Text(automatic.message)
                    } else if library.pendingDeletionCount > 0 {
                        Image(systemName: "icloud.slash")
                        Text("Exclusão aguardando iCloud")
                            .help("A exclusão está salva neste Mac e será sincronizada quando a conexão retornar.")
                    } else if !library.pendingCaptureIDs.isEmpty {
                        Image(systemName: "icloud.and.arrow.up")
                        Text("Gravações aguardando envio")
                            .help("O áudio está salvo neste Mac. O envio ao iCloud será retomado automaticamente; Atualizar tenta novamente.")
                    } else if library.captureRecoveryWarning != nil {
                        Button("Revisar gravações", systemImage: "exclamationmark.triangle") {
                            showingCaptureRecovery = true
                        }
                        .buttonStyle(.plain)
                        .help(library.captureRecoveryWarning ?? "")
                        .accessibilityIdentifier("mac.captureRecovery")
                    } else if let warning = library.localStorageWarning {
                        Image(systemName: "exclamationmark.triangle")
                        Text("Armazenamento local precisa de atenção").help(warning)
                    } else if library.syncWarning != nil {
                        Image(systemName: "icloud.slash")
                        Text("Biblioteca offline").help(library.syncWarning ?? "")
                    } else {
                        Image(systemName: "icloud").foregroundStyle(.tint)
                        Text(library.lastRefresh == nil ? "iCloud privado" : "Biblioteca atualizada")
                    }
                    Spacer()
                    if !searchText.isEmpty, !searchIndex.unreadableIDs.isEmpty {
                        Image(systemName: "exclamationmark.triangle")
                            .help("Algumas transcrições locais não puderam ser consultadas. Os arquivos foram preservados; a busca pode estar incompleta.")
                            .accessibilityLabel("Busca local parcialmente indisponível")
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
                .padding(.horizontal, 20).padding(.vertical, 14)
                }
            }
            .navigationTitle("Prometheus")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("Importar áudio", systemImage: "square.and.arrow.down") { showingAudioImport = true }
                        .disabled(!library.isCaptureLibraryReady || recording.hasSession || recording.libraryMaintenanceActive)
                        .accessibilityIdentifier("mac.importExternalAudio")
                }
                ToolbarItem(placement: .secondaryAction) {
                    Button("Recuperar gravações", systemImage: "exclamationmark.triangle") {
                        showingCaptureRecovery = true
                    }.accessibilityIdentifier("mac.openCaptureRecovery")
                }
                ToolbarItem(placement: .destructiveAction) {
                    Button("Excluir gravação", systemImage: "trash", role: .destructive) {
                        if let selection { requestDeletion(id: selection) }
                    }
                    .help("Excluir a gravação selecionada de todos os aparelhos sincronizados")
                    .accessibilityIdentifier("mac.deleteRecording")
                    .disabled(selection.map { library.deletingRecordingIDs.contains($0) } ?? true)
                }
                ToolbarItem(placement: .primaryAction) {
                    Button { Task { await library.refresh(userInitiated: true) } } label: {
                        Label("Atualizar biblioteca", systemImage: "arrow.clockwise")
                    }
                    .help("Atualizar biblioteca (⌘R)")
                    .keyboardShortcut("r", modifiers: .command)
                    .disabled(library.isRefreshing || !library.syncEnabled)
                }
            }
            .frame(minWidth: 260, idealWidth: 300, maxWidth: 360)
        } detail: {
            if showingRecorder || recording.hasSession {
                ScrollView {
                    MacRecordingPanel(recording: recording, ready: library.isCaptureLibraryReady,
                        close: { showingRecorder = false }).frame(maxWidth: .infinity)
                }
            } else if let recording = library.recordings.first(where: { $0.id == selection }) {
                RecordingDetailView(recording: recording, library: library, playback: playback, transcription: transcription, diarization: diarization, automatic: automatic,
                    searchNavigation: searchNavigation,
                    importAudio: { Task { await library.importAudio(for: recording.id) } })
                    // Cada reunião possui seu próprio rascunho de edição e feedback.
                    .id(recording.id)
            } else {
                ContentUnavailableView("Selecione uma reunião", systemImage: "waveform",
                    description: Text("Ouça, consulte a transcrição e refine os resultados no seu Mac."))
            }
        }
        .navigationSplitViewStyle(.balanced)
        .sheet(isPresented: $showingCaptureRecovery) {
            MacCaptureRecoveryView(library: library, recording: recording)
        }
        .sheet(isPresented: $showingAudioImport) {
            ExternalAudioImportView(captureIsActive: { recording.hasSession || recording.libraryMaintenanceActive }) { prepared, title, date in
                guard !recording.hasSession, !recording.libraryMaintenanceActive else { throw ExternalAudioImportError.captureActive }
                recording.libraryMaintenanceActive = true
                defer { recording.libraryMaintenanceActive = false }
                let id = try await library.localRecordingStore.importAudio(prepared, title: title, date: date,
                    known: library.recordings.map(\.envelope))
                await library.reloadLocalRecordings()
                selection = id; showingRecorder = false
                Task { await library.publishLocalRecordings() }
            }
        }
        .task(id: MeetingReviewNavigation.shared.revision) {
            let navigation = MeetingReviewNavigation.shared
            guard navigation.pending, !recording.hasSession else { return }
            showingRecorder = false
            searchText = ""
            let target = library.recordings.first { $0.id == selection } ?? library.recordings.first
            navigation.targetRecordingID = target?.id
            selection = target?.id
            navigation.pending = false
        }
        .onChange(of: selection) { _, _ in
            playback.stop()
            if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { openSearchOccurrence() }
        }
        .onChange(of: showingRecorder) { _, showing in
            if showing { playback.stop(); transcription.cancel(); diarization.cancel() }
        }
        .onChange(of: recording.hasSession) { _, active in
            if active { playback.stop(); transcription.cancel(); diarization.cancel() }
            else { rebuildSearch() }
        }
        .onChange(of: library.recordings.map(\.envelope), initial: true) { _, _ in rebuildSearch() }
        .onChange(of: transcription.checkpoints) { _, _ in rebuildSearch() }
        .onChange(of: recording.lastSavedID) { _, id in
            if let id { selection = id; showingRecorder = false }
        }
        .onChange(of: selection) { old, new in
            if old != new && !recording.hasSession { showingRecorder = false }
        }
        .onChange(of: library.deletedRecordingIDs, initial: true) { _, ids in
            transcription.forgetDeletedRecordings(ids)
            diarization.forgetDeletedRecordings(ids)
        }
        .onChange(of: library.recordings.map(\.id), initial: true) { _, ids in
            if let active = transcription.activeRecordingID, !ids.contains(active) { transcription.cancel() }
            if let active = transcription.analyzingRecordingID, !ids.contains(active) { transcription.cancel() }
            if let active = diarization.activeRecordingID, !ids.contains(active) { diarization.cancel() }
            if !ids.contains(where: { $0 == selection }) { selection = ids.first }
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled else { return }
                await library.refresh()
                automatic.tick(library: library, transcription: transcription)
            }
        }
        .task(id: library.syncEnabled) {
            guard library.syncEnabled else { return }
            while !Task.isCancelled {
                await UserSettingsStore.shared.synchronize(enabled: library.syncEnabled)
                try? await Task.sleep(for: .seconds(60))
            }
        }
        .recordingDeletionAlert(presentation: $deletionPresentation) { id in
            Task { await library.deleteRecording(id: id) }
        }
        .onChange(of: library.errorMessage) { _, message in
            guard let message else { return }
            deletionPresentation = .operationFailure(message)
            library.dismissError()
        }
    }

    private func requestDeletion(id: UUID) {
        guard let recording = library.recordings.first(where: { $0.id == id }) else { return }
        deletionPresentation = .confirmation(.init(id: id, title: recording.envelope.title))
    }

    private func rebuildSearch() {
        Task {
            await searchIndex.rebuild(envelopes: library.recordings.map(\.envelope), recent: transcription.checkpoints,
                mayContinue: { !recording.hasSession })
        }
    }

    private func openSearchOccurrence() {
        guard let candidate = visibleRecordings.first(where: { $0.id == selection }) ?? visibleRecordings.first,
              let match = searchMatch(for: candidate) else { return }
        selection = candidate.id
        searchNavigation = .init(recordingID: candidate.id, match: match)
    }
}

private struct RecordingRow: View {
    let recording: MacCloudRecording
    let title: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "waveform")
                .font(.title3).foregroundStyle(.tint)
                .frame(width: 28).padding(.top, 3)
            VStack(alignment: .leading, spacing: 7) {
                Text(title).font(.headline).lineLimit(2)
                Text(recording.envelope.createdAt, format: .dateTime.day().month(.abbreviated).hour().minute())
                    .font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    Text(formattedDuration(recording.envelope.duration)).monospacedDigit()
                    Text("·")
                    Label(stateLabel, systemImage: stateSymbol)
                }
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }

    private var stateLabel: String {
        switch recording.state {
        case .available: "iCloud"
        case .importing: "Baixando áudio"
        case .imported: "Neste Mac"
        case .failed: "Tentar download"
        }
    }

    private var stateSymbol: String {
        switch recording.state {
        case .available: "icloud"
        case .importing: "arrow.down.circle"
        case .imported: "checkmark.circle"
        case .failed: "exclamationmark.triangle"
        }
    }
}

private struct RecordingDetailView: View {
    enum Section: String, CaseIterable, Identifiable {
        case overview = "Visão geral"
        case transcript = "Transcrição"
        case speakers = "Falantes"
        case results = "Resultados"
        var id: Self { self }
    }

    let recording: MacCloudRecording
    let library: CloudLibraryViewModel
    let playback: MacAudioPlaybackController
    let transcription: MacTranscriptionCoordinator
    let diarization: MacDiarizationCoordinator
    let automatic: MacAutomaticProcessingCoordinator
    let searchNavigation: MacSearchNavigation?
    let importAudio: () -> Void
    @State private var section: Section = .overview
    @AppStorage("macRefinementProfile") private var refinementProfile: MacRefinementProfile = .quality
    @State private var speakerNames = [UUID: String]()
    @State private var savedSpeakerNames = [UUID: String]()
    @State private var exportMessage: String?
    @State private var exportError: String?
    @State private var transcriptPage = 0
    @State private var editingMeeting = false
    @State private var pendingReading: MacReadingSelection?
    @State private var readingError: String?
    @State private var savingReading = false
    @State private var searchVersion: MacReadingSource?
    @State private var searchMessage: String?
    private var presentation: CloudRecordingEnvelope { library.presentationEnvelope(for: recording.envelope) }
    private struct ReadingInputs: Equatable, Sendable {
        let envelope: CloudRecordingEnvelope
        let checkpoint: MacTranscriptionCheckpoint?
        let refinement: CloudMacRefinement?
    }
    @State private var readingVersions: [MacReadingVersion] = []
    @State private var validatedReadingInputs: ReadingInputs?
    private var readingsReady: Bool { validatedReadingInputs == readingInputs }
    private struct SearchReadingKey: Equatable {
        let navigationID: UUID?
        let ready: Bool
        let selections: [MacReadingSelection]
    }
    private var readingInputs: ReadingInputs {
        .init(envelope: recording.envelope, checkpoint: transcription.checkpoints[recording.id],
              refinement: library.refinement(for: recording.id))
    }
    private var reading: MacReadingVersion? {
        MacReadingPolicy.resolve(library.readingSelections[recording.id], versions: readingVersions,
            preferMac: MacReadingPolicy.prefersMac(recording.envelope))
    }
    private var displayedReading: MacReadingVersion? {
        searchVersion.flatMap { source in readingVersions.first { $0.id == source } } ?? reading
    }

    private var importedAudioURL: URL? {
        guard recording.envelope.audio.format == "m4a",
              case let .imported(directory) = recording.state,
              let artifact = recording.envelope.audio.artifacts.first,
              artifact.remoteName == "audio.m4a" else { return nil }
        let url = directory.appendingPathComponent(artifact.remoteName)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                header
                if let metadataState = library.metadataStates[recording.id], !metadataState.conflicts.isEmpty {
                    MeetingPanel("Edições a revisar", symbol: "square.and.pencil") {
                        MeetingMetadataConflictView(local: .init(title: presentation.title, notes: presentation.notes), state: metadataState) { field, keepLocal, version in
                            try await library.resolveMeetingMetadata(field, keepLocal: keepLocal, expectedRemoteVersion: version, recordingID: recording.id)
                        }
                    }
                }
                if let error = library.metadataErrors[recording.id] { Text(error).font(.callout).foregroundStyle(.secondary) }
                readingControls
                if let status = automatic.status(for: recording.envelope, library: library) {
                    MeetingPanel("Processamento automático", symbol: "desktopcomputer") {
                        MacAutomaticStatusContent(status: status,
                            canRetry: !transcription.isBusy && automatic.activeRecordingID == nil) {
                            automatic.retry(recording.envelope, library: library, transcription: transcription)
                        }
                    }
                }
                if let searchMessage {
                    Text(searchMessage).font(.callout).foregroundStyle(.secondary)
                    Button("Voltar à versão principal") { searchVersion = nil; self.searchMessage = nil; transcriptPage = 0 }
                        .buttonStyle(.link)
                }
                switch section {
                case .overview: overview
                case .transcript: transcript
                case .speakers: speakers
                case .results: results
                }
                if let exportMessage {
                    Label(exportMessage, systemImage: "checkmark.circle").foregroundStyle(.secondary)
                }
                if let exportError { Text(exportError).foregroundStyle(.red) }
            }
            .font(.body)
            .padding(.horizontal, 32).padding(.top, 28).padding(.bottom, 24)
            .frame(maxWidth: 960, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .scrollEdgeEffectStyle(.soft, for: .all)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            audioDock.padding(.horizontal, 24).padding(.bottom, 18).padding(.top, 10)
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Editar reunião", systemImage: "square.and.pencil") { editingMeeting = true }
                    .help("Editar título e notas neste Mac")
                    .accessibilityIdentifier("mac.editMeeting")
            }
            ToolbarItem(placement: .principal) {
                Picker("Seção da reunião", selection: $section) {
                    ForEach(Section.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented).frame(minWidth: 390, idealWidth: 440, maxWidth: 480)
            }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button("Áudio da reunião (.m4a)") {
                        guard let url = importedAudioURL else { return }
                        do {
                            if let copy = try MacMeetingExport.saveOriginalAudio(url, title: presentation.title) {
                                exportMessage = "Cópia salva em \(copy.lastPathComponent)."
                            }
                        } catch { exportError = error.localizedDescription }
                    }.disabled(importedAudioURL == nil)
                    ForEach(MacMeetingExport.Format.allCases, id: \.fileExtension) { format in
                        Button(format.title) { export(format) }
                    }
                } label: { Label("Exportar uma cópia", systemImage: "square.and.arrow.up") }
                .help("Exportar transcrição ou reunião completa")
            }
        }
        .task(id: readingInputs) {
            let inputs = readingInputs
            validatedReadingInputs = nil
            readingVersions = []
            let worker = Task.detached(priority: .userInitiated) {
                MacReadingPolicy.versions(envelope: inputs.envelope, checkpoint: inputs.checkpoint,
                                          refinement: inputs.refinement, shouldCancel: { Task.isCancelled })
            }
            let versions = await withTaskCancellationHandler { await worker.value }
                onCancel: { worker.cancel() }
            guard !Task.isCancelled, inputs == readingInputs else { return }
            readingVersions = versions
            validatedReadingInputs = inputs
        }
        .task(id: recording.envelope.transcript?.id) {
            transcriptPage = 0
            await library.loadRefinement(for: recording.id)
        }
        .task(id: MeetingReviewNavigation.shared.targetRecordingID) {
            if MeetingReviewNavigation.shared.targetRecordingID == recording.id { section = .results }
        }
        .task(id: recording.envelope.audio) {
            // Resultados e exportação funcionam ao reabrir, mesmo sem visitar
            // a aba Transcrição antes de consultar o resumo local.
            await transcription.load(recording.envelope)
            await diarization.refreshPresentation(recording.envelope, transcription: transcription)
        }
        .sheet(isPresented: $editingMeeting) {
            MacMeetingEditor(recordingID: recording.id, library: library, title: presentation.title, notes: presentation.notes)
        }
        .task(id: SearchReadingKey(navigationID: searchNavigation?.id, ready: readingsReady,
                                  selections: readingVersions.map(\.selection))) {
            guard let target = searchNavigation, target.recordingID == recording.id else { return }
            await transcription.load(recording.envelope)
            guard !Task.isCancelled, searchNavigation?.id == target.id else { return }
            let match = target.match
            switch MacSearchReadingResolution.resolve(match, versions: readingVersions, ready: readingsReady) {
            case .waiting: return
            case .available(let version):
                searchVersion = version.id
                section = match.timestamp != nil || match.field.hasPrefix("Transcrição") ? .transcript : .results
                if let timestamp = match.timestamp {
                    transcriptPage = Int(max(0, timestamp) / MacTranscriptPresentation.windowDuration)
                    if let url = importedAudioURL { playback.pause(); playback.seek(to: timestamp, url: url); playback.pause() }
                }
                searchMessage = "Ocorrência em \(version.title). A versão principal não foi alterada."
            case .unavailable:
                section = .overview
                searchMessage = "Ocorrência em \(match.field). Se o conteúdo mudou, execute a busca novamente."
            }
        }
        .alert("Usar esta versão como principal?", isPresented: Binding(
            get: { pendingReading != nil }, set: { if !$0 { pendingReading = nil } }
        ), presenting: pendingReading) { selection in
            Button("Cancelar", role: .cancel) { pendingReading = nil }
            Button("Usar no Mac") { saveReading(selection); pendingReading = nil }
        } message: { _ in
            Text("A leitura principal deste Mac será alterada. O áudio, as versões originais e a escolha do iPhone não mudam. Você pode restaurar a versão original a qualquer momento.")
        }
    }

    @ViewBuilder private var readingControls: some View {
        if MacReadingPolicy.prefersMac(recording.envelope) {
            Text(reading?.id == .local || reading?.id == .refined
                ? "Versão do Mac · principal automática"
                : "Preferir Mac · a transcrição do iPhone fica disponível até a versão do Mac chegar.")
                .font(.callout).foregroundStyle(.secondary)
        } else if let reading {
            MeetingPanel("Versão principal neste Mac", symbol: "doc.text") {
                Text(reading.title).font(.headline)
                if let saved = library.readingSelections[recording.id], saved != reading.selection {
                    Text("A versão escolhida mudou ou não está disponível. A versão válida acima está sendo exibida; nenhum conteúdo foi apagado.")
                        .foregroundStyle(.secondary)
                }
                HStack {
                    Menu("Escolher versão") {
                        ForEach(readingVersions) { option in
                            Button(option.title) { pendingReading = option.selection }
                                .disabled(option.selection == reading.selection)
                        }
                    }.buttonStyle(.glass).controlSize(.large).disabled(savingReading)
                    if library.readingSelections[recording.id] != nil {
                        Button("Restaurar leitura original") { saveReading(nil) }
                            .buttonStyle(.glass).controlSize(.large).disabled(savingReading)
                    }
                }
                Text("Escolha local e reversível. Não inicia outro processamento nem substitui os arquivos originais.")
                    .font(.caption).foregroundStyle(.secondary)
                if let readingError { Text(readingError).foregroundStyle(.red) }
            }
        }
    }

    private func saveReading(_ selection: MacReadingSelection?) {
        savingReading = true
        readingError = nil
        Task {
            defer { savingReading = false }
            do {
                try await library.chooseReading(selection, recordingID: recording.id, checkpoint: transcription.checkpoints[recording.id])
                searchVersion = nil
                searchMessage = nil
                transcriptPage = 0
            } catch { readingError = error.localizedDescription }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(presentation.title)
                .font(.largeTitle.bold()).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 18) { meetingMetadata }
                VStack(alignment: .leading, spacing: 8) { meetingMetadata }
            }
            .font(.callout).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var meetingMetadata: some View {
        Label {
            Text(recording.envelope.createdAt, format: .dateTime.day().month(.wide).hour().minute())
        } icon: { Image(systemName: "calendar") }
        Label(formattedDuration(recording.envelope.duration), systemImage: "clock")
        if let checkpoint = transcription.checkpoints[recording.id], checkpoint.matches(recording.envelope),
           checkpoint.diarizationComplete == true, !MacDiarizationPresentation.speakerIDs(in: checkpoint).isEmpty {
            let count = MacDiarizationPresentation.speakerIDs(in: checkpoint).count
            Label(count == 1 ? "1 voz no Mac" : "\(count) vozes no Mac", systemImage: "person.2")
        } else if let speakers = recording.envelope.speakers, !speakers.isEmpty {
            Label(speakers.count == 1 ? "1 falante" : "\(speakers.count) falantes", systemImage: "person.2")
        }
        if library.localRecordingIDs.contains(recording.id) {
            Label(library.captureUploadMessages[recording.id] ?? "Aguardando envio ao iPhone", systemImage: "desktopcomputer")
        } else {
            Label("iCloud privado", systemImage: "checkmark.icloud")
        }
    }

    private var overview: some View {
        VStack(alignment: .leading, spacing: 22) {
            if let analysis = reading?.analysis {
                MeetingPanel("Resumo", symbol: "text.alignleft") {
                    Text(analysis.summary).font(.title3).lineSpacing(6).textSelection(.enabled)
                    Button("Ver resultados e tarefas") { section = .results }.buttonStyle(.link)
                }
            } else {
                MeetingPanel("Sua reunião, organizada", symbol: "text.bubble") {
                    Text(recording.envelope.transcript == nil
                        ? "Abra Transcrição para processar o áudio localmente no Mac."
                        : "A transcrição está disponível. Você já pode consultar as falas e gerar um resumo no Mac.")
                        .foregroundStyle(.secondary)
                    Button(recording.envelope.transcript == nil ? "Ver transcrição" : "Consultar transcrição") {
                        section = .transcript
                    }
                    .buttonStyle(.bordered)
                }
            }
            MeetingPanel(importedAudioURL.flatMap { ExternalAudioImport.localSourceURL(beside: $0) } == nil ? "Áudio original" : "Áudio importado", symbol: "waveform") {
                if let audio = importedAudioURL, let source = ExternalAudioImport.localSourceURL(beside: audio) {
                    ShareLink("Compartilhar arquivo recebido", item: source)
                }
                HStack {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("\(formattedDuration(recording.envelope.duration)) de gravação").font(.headline)
                        Text(importedAudioURL == nil ? "Disponível no seu iCloud privado" : "Cópia disponível neste Mac")
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let url = importedAudioURL {
                        Button("Mostrar no Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                            .buttonStyle(.bordered)
                    }
                }
            }
            if !presentation.notes.isEmpty {
                MeetingPanel("Notas", symbol: "note.text") {
                    Text(presentation.notes).lineSpacing(5).textSelection(.enabled)
                }
            }
            Button("Editar título e notas", systemImage: "square.and.pencil") { editingMeeting = true }
                .buttonStyle(.glass).controlSize(.large)
        }
    }

    private var audioDock: some View {
        VStack(spacing: 8) {
            if let url = importedAudioURL {
                PlaybackControls(playback: playback, url: url, fallbackDuration: recording.envelope.duration)
            } else {
                HStack(spacing: 14) {
                    Image(systemName: "waveform").font(.title2).foregroundStyle(.tint)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Áudio original").font(.headline)
                        Text("\(formattedDuration(recording.envelope.duration)) · Disponível no iCloud")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 12)
                    switch recording.state {
                    case .importing:
                        ProgressView("Baixando…").controlSize(.small)
                    case .imported:
                        Text("Cópia em segmentos disponível").font(.caption).foregroundStyle(.secondary)
                    case .available, .failed:
                        Button(action: importAudio) { Label("Baixar áudio", systemImage: "arrow.down") }
                            .buttonStyle(.borderedProminent).controlSize(.large)
                    }
                }
                if case let .failed(message) = recording.state {
                    Text(message).font(.caption).foregroundStyle(.red)
                }
            }
        }
        .padding(18)
        .frame(maxWidth: 900)
        .background(.background.secondary, in: .rect(cornerRadius: 24))
    }

    private var transcript: some View {
        VStack(alignment: .leading, spacing: 22) {
            if displayedReading?.id == .local {
                MacTranscriptionPanel(envelope: recording.envelope, audioURL: importedAudioURL,
                    coordinator: transcription, playback: playback, library: library, diarization: diarization)
            } else {
                phoneTranscript
                DisclosureGroup("Processamento no Mac") {
                    MacTranscriptionPanel(envelope: recording.envelope, audioURL: importedAudioURL,
                        coordinator: transcription, playback: playback, library: library,
                        diarization: diarization, showsTranscript: false)
                }
            }
        }
    }

    private var phoneTranscript: some View {
        MeetingPanel(displayedReading?.title ?? "Transcrição", symbol: "text.bubble") {
            if let transcript = displayedReading?.transcript {
                Label(transcript.languageIdentifier, systemImage: "character.bubble")
                    .font(.caption).foregroundStyle(.secondary)
                if importedAudioURL == nil {
                    Text("Baixe o áudio pelo player abaixo para ouvir os trechos.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                if transcript.segments.isEmpty {
                    Text(transcript.text).lineSpacing(6).textSelection(.enabled)
                } else {
                    transcriptPagination(transcript)
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(MacTranscriptPresentation.paragraphs(in: transcript, page: transcriptPage)) { segment in
                            TranscriptSegmentRow(segment: segment,
                                speakerName: speakerName(for: segment.speakerID),
                                playback: playback, audioURL: importedAudioURL)
                            Divider()
                        }
                    }
                }
            } else {
                ContentUnavailableView("Aguardando transcrição", systemImage: "text.bubble",
                    description: Text("O conteúdo aparecerá após o processamento no iPhone."))
                    .frame(maxWidth: .infinity).padding(.vertical, 20)
            }
        }
    }

    @ViewBuilder private func transcriptPagination(_ transcript: CloudTranscript) -> some View {
        let pages = MacTranscriptPresentation.pageCount(for: transcript)
        if pages > 1 {
            HStack {
                Picker("Trecho", selection: $transcriptPage) {
                    ForEach(0 ..< pages, id: \.self) { index in
                        let start = Double(index) * MacTranscriptPresentation.windowDuration
                        Text("\(formattedDuration(start)) – \(formattedDuration(start + MacTranscriptPresentation.windowDuration))")
                            .tag(index)
                    }
                }
                .frame(maxWidth: 260)
                Spacer()
                Button { transcriptPage -= 1 } label: { Label("Trecho anterior", systemImage: "chevron.left") }
                    .labelStyle(.iconOnly).disabled(transcriptPage == 0)
                Text("\(transcriptPage + 1) de \(pages)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Button { transcriptPage += 1 } label: { Label("Próximo trecho", systemImage: "chevron.right") }
                    .labelStyle(.iconOnly).disabled(transcriptPage >= pages - 1)
            }
        }
    }

    private var speakers: some View {
        VStack(alignment: .leading, spacing: 22) {
        MacSpeakersPanel(envelope: recording.envelope, audioURL: importedAudioURL,
            transcription: transcription, diarization: diarization, playback: playback)
        MeetingPanel("Falantes", symbol: "person.2") {
            let speakers = recording.envelope.speakers ?? []
            if speakers.isEmpty {
                ContentUnavailableView("Nenhum falante disponível", systemImage: "person.2",
                    description: Text("As vozes identificadas no iPhone aparecerão aqui."))
                    .frame(maxWidth: .infinity).padding(.vertical, 20)
            } else {
                Text("Ouça uma fala e dê um nome a cada voz. Os nomes serão sincronizados com o iPhone.")
                    .foregroundStyle(.secondary)
                ForEach(speakers) { speaker in
                    HStack(spacing: 16) {
                        Image(systemName: "person.crop.circle.fill")
                            .font(.largeTitle).foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 6) {
                            Text(speaker.localLabel).font(.caption).foregroundStyle(.secondary)
                            TextField("Nome do falante", text: speakerNameBinding(for: speaker))
                                .textFieldStyle(.roundedBorder).controlSize(.large)
                                .accessibilityLabel("Nome de \(speaker.localLabel)")
                        }
                        if let url = importedAudioURL, let sample = recording.envelope.transcript?.segments.first(where: { $0.speakerID == speaker.id }) {
                            Button { playback.play(from: sample.startTime, url: url) } label: {
                                Label("Ouvir voz", systemImage: "play.fill")
                            }
                            .buttonStyle(.bordered).controlSize(.large)
                        }
                    }
                    .padding(.vertical, 10)
                    Divider()
                }
                speakerSaveControls(for: speakers)
            }
        }
        }
    }

    private var results: some View {
        let cloudEnabledAtReview = library.syncEnabled
        return VStack(alignment: .leading, spacing: 22) {
            if let checkpoint = transcription.checkpoints[recording.id], checkpoint.matches(recording.envelope),
               let analysis = checkpoint.analysis {
                analysisContent(analysis, title: "Resultado da transcrição do Mac")
                MacOrganizerPanel(envelope: recording.envelope, transcript: checkpoint.transcript, analysis: analysis, sourceIsCurrent: {
                    library.syncEnabled == cloudEnabledAtReview
                        && library.recordings.contains { $0.id == recording.id && $0.envelope.audio == recording.envelope.audio } && !library.deletedRecordingIDs.contains(recording.id)
                        && transcription.checkpoints[recording.id]?.analysis?.id == analysis.id
                        && transcription.checkpoints[recording.id]?.matches(recording.envelope) == true
                }, cloudCoordination: cloudEnabledAtReview ? CloudOrganizerCreationStore.live : nil)
            }
            if let refinement = library.refinement(for: recording.id) {
                analysisContent(refinement.analysis, title: "Resultado refinado no Mac")
                if let transcript = recording.envelope.transcript {
                    MacOrganizerPanel(envelope: recording.envelope, transcript: transcript, analysis: refinement.analysis, sourceIsCurrent: {
                        library.syncEnabled == cloudEnabledAtReview
                            && library.recordings.contains { $0.id == recording.id && $0.envelope.transcript?.id == transcript.id }
                            && !library.deletedRecordingIDs.contains(recording.id)
                            && library.refinement(for: recording.id)?.id == refinement.id
                    }, cloudCoordination: cloudEnabledAtReview ? CloudOrganizerCreationStore.live : nil)
                }
                if library.isRefinementPendingUpload(for: recording.id) {
                    Label("Salvo neste Mac · aguardando envio ao iPhone", systemImage: "icloud.and.arrow.up")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            MeetingPanel("Refinar no Mac", symbol: "sparkles") { macRefinementActions }
            if let analysis = recording.envelope.analysisForCurrentTranscript {
                analysisContent(analysis, title: "Resultado do iPhone")
                if let transcript = recording.envelope.transcript {
                    MacOrganizerPanel(envelope: recording.envelope, transcript: transcript, analysis: analysis, sourceIsCurrent: {
                        library.syncEnabled == cloudEnabledAtReview
                            && library.recordings.contains { $0.id == recording.id && $0.envelope.analysisForCurrentTranscript?.id == analysis.id }
                            && !library.deletedRecordingIDs.contains(recording.id)
                    }, cloudCoordination: cloudEnabledAtReview ? CloudOrganizerCreationStore.live : nil)
                }
            }
        }
    }

    @ViewBuilder private var macRefinementActions: some View {
        if recording.envelope.transcript == nil {
            Text("A transcrição precisa estar disponível para gerar o resumo e as tarefas.")
                .foregroundStyle(.secondary)
        } else if library.refiningRecordingID == recording.id {
            ProgressView("Gerando resumo e tarefas…")
        } else {
            Text("Gere um novo resumo, decisões e tarefas com a inteligência local da Apple.")
                .foregroundStyle(.secondary)
            HStack(spacing: 14) {
                Picker("Perfil", selection: $refinementProfile) {
                    ForEach(MacRefinementProfile.allCases) { Text($0.title).tag($0) }
                }
                .frame(maxWidth: 230)
                Button("Gerar resultado refinado") {
                    Task { await library.refine(recordingID: recording.id, profile: refinementProfile) }
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                .disabled(library.refiningRecordingID != nil)
            }
            if let error = library.refinementError(for: recording.id) {
                Text(error).font(.callout).foregroundStyle(.red)
            }
        }
    }

    private func analysisContent(_ analysis: CloudMeetingAnalysis, title: String) -> some View {
        MeetingPanel(title, symbol: "text.alignleft") {
            if !analysis.summary.isEmpty {
                Text(analysis.summary).font(.title3).lineSpacing(6).textSelection(.enabled)
            }
            ForEach(groupedAnalysisItems(for: analysis), id: \.title) { group in
                VStack(alignment: .leading, spacing: 14) {
                    Divider().padding(.vertical, 4)
                    Text(group.title).font(.headline)
                    ForEach(group.items) { item in
                        AnalysisItemRow(item: item, playback: playback, audioURL: importedAudioURL)
                    }
                }
            }
        }
    }

    private func groupedAnalysisItems(for analysis: CloudMeetingAnalysis) -> [(title: String, items: [CloudAnalysisItem])] {
        let labels = [("keyPoint", "Pontos principais"), ("topic", "Tópicos"), ("decision", "Decisões"),
            ("actionItem", "Tarefas"), ("followUp", "Acompanhamentos")]
        return labels.compactMap { kind, title in
            let matching = analysis.items.filter { $0.kind == kind }
            return matching.isEmpty ? nil : (title, matching)
        }
    }

    private func speakerName(for id: UUID?) -> String? {
        if displayedReading?.id == .local, let id, let checkpoint = transcription.checkpoints[recording.id] {
            return MacDiarizationPresentation.name(for: id, in: checkpoint)
        }
        guard let id, let speaker = (recording.envelope.speakers ?? []).first(where: { $0.id == id }) else { return nil }
        let name = speakerName(for: speaker)
        return name.isEmpty ? speaker.localLabel : name
    }

    private func speakerName(for speaker: CloudSpeaker) -> String {
        speakerNames[speaker.id] ?? savedSpeakerNames[speaker.id] ?? speaker.displayName
    }

    private func speakerNameBinding(for speaker: CloudSpeaker) -> Binding<String> {
        Binding(get: { speakerName(for: speaker) }, set: { speakerNames[speaker.id] = String($0.prefix(80)) })
    }

    private func hasSpeakerNameChanges(_ speakers: [CloudSpeaker]) -> Bool {
        speakers.contains { speakerName(for: $0) != (savedSpeakerNames[$0.id] ?? $0.displayName) }
    }

    private func export(_ format: MacMeetingExport.Format) {
        exportMessage = nil
        exportError = nil
        do {
            guard let url = try MacMeetingExport.save(envelope: presentation,
                refinement: library.refinement(for: recording.id), format: format,
                localVersion: transcription.checkpoints[recording.id], readingVersion: reading) else { return }
            exportMessage = "Cópia salva em \(url.lastPathComponent)."
        } catch { exportError = "Não foi possível exportar esta cópia: \(error.localizedDescription)" }
    }

    @ViewBuilder private func speakerSaveControls(for speakers: [CloudSpeaker]) -> some View {
        if library.isSavingSpeakerEdits(for: recording.id) {
            ProgressView("Salvando nomes…").controlSize(.small)
        } else {
            Button("Salvar nomes no iPhone") {
                let proposed = speakers.reduce(into: [UUID: String]()) { $0[$1.id] = speakerName(for: $1) }
                Task {
                    if await library.saveSpeakerNames(recordingID: recording.id, names: proposed) {
                        for speaker in speakers { savedSpeakerNames[speaker.id] = speakerName(for: speaker) }
                    }
                }
            }
            .buttonStyle(.borderedProminent).controlSize(.large)
            .disabled(recording.envelope.transcript == nil || !hasSpeakerNameChanges(speakers)
                || library.savingSpeakerEditsRecordingID != nil)
        }
        if let error = library.speakerEditError(for: recording.id) {
            Text(error).font(.caption).foregroundStyle(.red)
        }
    }
}

/// Conteúdo fica em uma superfície estável; Liquid Glass é reservado à camada
/// de navegação e ao player flutuante, conforme a orientação da Apple.
struct MeetingPanel<Content: View>: View {
    let title: String
    let symbol: String
    @ViewBuilder let content: Content

    init(_ title: String, symbol: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.symbol = symbol
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Label(title, systemImage: symbol).font(.headline)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(24)
        .background(.background.secondary, in: .rect(cornerRadius: 20))
    }
}

private struct PlaybackControls: View {
    let playback: MacAudioPlaybackController
    let url: URL
    let fallbackDuration: TimeInterval
    private var maximum: TimeInterval { max(playback.duration, fallbackDuration, 0.01) }

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 18) {
                Button { playback.skip(by: -15, url: url) } label: {
                    Label("Voltar 15 segundos", systemImage: "gobackward.15")
                }
                .labelStyle(.iconOnly).buttonStyle(.glass).buttonBorderShape(.circle)
                .controlSize(.large).font(.title2)
                .help("Voltar 15 segundos")
                Button { playback.toggle(url: url) } label: {
                    Label(playback.state == .playing ? "Pausar áudio" : "Reproduzir áudio",
                        systemImage: playback.state == .playing ? "pause.fill" : "play.fill")
                        .font(.title2).frame(minWidth: 36, minHeight: 36)
                }
                .labelStyle(.iconOnly).buttonStyle(.glassProminent)
                .buttonBorderShape(.circle).controlSize(.extraLarge)
                .help(playback.state == .playing ? "Pausar áudio" : "Reproduzir áudio")
                Button { playback.skip(by: 15, url: url) } label: {
                    Label("Avançar 15 segundos", systemImage: "goforward.15")
                }
                .labelStyle(.iconOnly).buttonStyle(.glass).buttonBorderShape(.circle)
                .controlSize(.large).font(.title2)
                .help("Avançar 15 segundos")
                VStack(spacing: 4) {
                    Slider(value: Binding(get: { min(playback.elapsed, maximum) },
                        set: { playback.seek(to: $0, url: url) }), in: 0 ... maximum)
                        .accessibilityLabel("Posição da reprodução")
                    HStack {
                        Text(formattedDuration(playback.elapsed))
                        Spacer()
                        Text("−\(formattedDuration(maximum - playback.elapsed))")
                    }
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            if case let .failed(message) = playback.state {
                Text(message).font(.caption).foregroundStyle(.red)
            }
        }
    }
}

struct TranscriptSegmentRow: View {
    let segment: CloudTranscriptSegment
    let speakerName: String?
    let playback: MacAudioPlaybackController
    let audioURL: URL?

    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            if let audioURL {
                Button { playback.play(from: segment.startTime, url: audioURL) } label: {
                    Text(formattedDuration(segment.startTime)).monospacedDigit()
                }
                .buttonStyle(.link)
                .help("Ouvir a partir de \(formattedDuration(segment.startTime))")
                .accessibilityLabel("Ouvir trecho em \(formattedDuration(segment.startTime))")
                .frame(width: 60, alignment: .leading)
            } else {
                Text(formattedDuration(segment.startTime)).monospacedDigit().foregroundStyle(.secondary)
                    .frame(width: 60, alignment: .leading)
            }
            VStack(alignment: .leading, spacing: 7) {
                if let speakerName { Text(speakerName).font(.callout.weight(.semibold)).foregroundStyle(.tint) }
                Text(segment.text).font(.body).lineSpacing(5).textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 18)
    }
}

private struct AnalysisItemRow: View {
    let item: CloudAnalysisItem
    let playback: MacAudioPlaybackController
    let audioURL: URL?

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: item.kind == "actionItem" ? "circle" : "smallcircle.filled.circle")
                .foregroundStyle(.tint).padding(.top, 3)
            VStack(alignment: .leading, spacing: 6) {
                Text(item.text).lineSpacing(4).textSelection(.enabled)
                if let assignee = item.assignee, !assignee.isEmpty {
                    Text(assignee).font(.caption).foregroundStyle(.secondary)
                }
                if let timestamp = item.sourceTimestamp, timestamp.isFinite, timestamp >= 0 {
                    if let audioURL {
                        Button { playback.play(from: timestamp, url: audioURL) } label: {
                            Label(formattedDuration(timestamp), systemImage: "play.circle")
                        }
                        .buttonStyle(.link).font(.caption)
                    } else {
                        Text(formattedDuration(timestamp)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}
