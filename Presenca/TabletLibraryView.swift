import SwiftData
import SwiftUI

enum TabletMeetingSection: String, CaseIterable, Identifiable {
    case overview, transcript, speakers, results
    var id: Self { self }
    var title: String {
        switch self {
        case .overview: "Visão geral"
        case .transcript: "Transcrição"
        case .speakers: "Falantes"
        case .results: "Resultados"
        }
    }
}

/// O iPad usa os mesmos modelos e serviços do iPhone. Somente a navegação
/// muda; reduzir a janela não troca o motor nem recria uma sessão de captura.
struct TabletLibraryView: View {
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.modelContext) private var context
    @Environment(RecordingEngine.self) private var engine
    @Environment(CloudRecordingSyncCoordinator.self) private var cloud
    @Query(sort: \Recording.createdAt, order: .reverse) private var recordings: [Recording]
    @AppStorage("cloudSyncEnabled") private var syncEnabled = true
    @State private var selection: UUID?
    @State private var search = ""
    @State private var showingRecorder = false
    @State private var showingSettings = false
    @State private var showingAudioImport = false
    @State private var section = TabletMeetingSection.overview
    @State private var visibility = NavigationSplitViewVisibility.all
    @State private var preferredColumn = NavigationSplitViewColumn.sidebar
    @State private var deletion: RecordingDeletionPresentation?

    init(selectedRecordingID: UUID? = nil, initialSection: TabletMeetingSection = .overview) {
        _selection = State(initialValue: selectedRecordingID)
        _section = State(initialValue: initialSection)
    }

    private var visible: [Recording] {
        recordings.filter { recording in
            guard recording.modelContext != nil, !cloud.deletedRecordingIDs.contains(recording.id) else { return false }
            return search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || MeetingSearchPolicy.firstMatch(
                in: MeetingVersionSelection.resolve(recording).searchSnapshot(title: recording.title, notes: recording.notes),
                query: search) != nil
        }
    }
    private var ownsCapture: Bool {
        engine.isCapturing || engine.isFinalizing || engine.state == .requestingPermission
    }
    private var sidebarSelection: Binding<UUID?> {
        Binding(get: { selection }, set: {
            selection = $0
            section = .overview
            if !ownsCapture { showingRecorder = false }
        })
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $visibility, preferredCompactColumn: $preferredColumn) {
            List(selection: sidebarSelection) {
                Section {
                    ForEach(visible.map(LibraryRowSnapshot.init)) { recording in
                        NavigationLink(value: recording.id) {
                            HStack(alignment: .top, spacing: 12) {
                                Image(systemName: "waveform").foregroundStyle(.tint).padding(.top, 3)
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(recording.title).font(.headline).lineLimit(2)
                                    Text(recording.createdAt.formatted(date: .abbreviated, time: .shortened))
                                        .font(.caption).foregroundStyle(.secondary)
                                    Text(timeString(recording.duration)).font(.caption).monospacedDigit()
                                        .foregroundStyle(.secondary)
                                }
                            }.padding(.vertical, 6)
                        }
                        .contextMenu { Button("Excluir gravação", role: .destructive) { requestDeletion(recording) } }
                        .swipeActions(allowsFullSwipe: false) {
                            Button("Excluir") { requestDeletion(recording) }.tint(.red)
                        }
                    }
                } header: {
                    HStack { Text("Biblioteca"); Spacer(); Text("\(visible.count)").monospacedDigit() }
                }
            }
            .listStyle(.sidebar)
            .searchable(text: $search, prompt: "Buscar reuniões")
            .overlay {
                if visible.isEmpty {
                    if search.isEmpty {
                        ContentUnavailableView("Sua biblioteca", systemImage: "waveform",
                            description: Text("Grave aqui ou receba reuniões dos seus outros aparelhos."))
                    } else { ContentUnavailableView.search(text: search) }
                }
            }
            .navigationTitle("Prometheus")
            .navigationSplitViewColumnWidth(min: 260, ideal: 300, max: 360)
            .safeAreaInset(edge: .bottom) {
                RecordingStartButton(label: ownsCapture ? "Mostrar gravação em andamento" : "Iniciar gravação",
                    busy: engine.isFinalizing || engine.state == .requestingPermission) {
                    showingRecorder = true
                    preferredColumn = .detail
                }
                .keyboardShortcut("n", modifiers: .command)
                .accessibilityIdentifier("tablet.record")
                .frame(maxWidth: .infinity).padding(.vertical, 16).background(.bar)
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Importar áudio", systemImage: "square.and.arrow.down") { showingAudioImport = true }
                        .disabled(ownsCapture).accessibilityIdentifier("tablet.importAudio")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Ajustes", systemImage: "gearshape") { showingSettings = true }
                        .accessibilityIdentifier("tablet.settings")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Atualizar biblioteca", systemImage: "arrow.clockwise") {
                        Task { await cloud.syncPending(recordings: recordings, in: context, enabled: syncEnabled) }
                    }.disabled(!syncEnabled || ownsCapture)
                }
            }
        } detail: {
            if showingRecorder || ownsCapture {
                RecordView(startOnAppear: true, onSaved: { id in
                    selection = id
                    showingRecorder = false
                    section = .overview
                })
                .toolbar {
                    if !ownsCapture && engine.recoverableDraft == nil {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Biblioteca", systemImage: "xmark") { showingRecorder = false }
                        }
                    }
                }
            } else if let recording = recordings.first(where: {
                $0.modelContext != nil && $0.id == selection && !cloud.deletedRecordingIDs.contains($0.id)
            }) {
                NavigationStack {
                    MeetingDetailView(recording: recording, tabletSection: section)
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .principal) {
                                if sizeClass == .compact || typeSize.isAccessibilitySize {
                                    Picker("Seção", selection: $section) {
                                        ForEach(TabletMeetingSection.allCases) { Text($0.title).tag($0) }
                                    }.pickerStyle(.menu)
                                } else {
                                Picker("Seção", selection: $section) {
                                    ForEach(TabletMeetingSection.allCases) { Text($0.title).tag($0) }
                                }
                                .pickerStyle(.segmented)
                                .frame(maxWidth: 540)
                                .accessibilityIdentifier("tablet.meetingSections")
                                }
                            }
                        }
                }.id(recording.id)
            } else {
                ContentUnavailableView("Selecione uma reunião", systemImage: "waveform",
                    description: Text("Ouça o áudio, consulte a transcrição e revise os resultados."))
            }
        }
        .navigationSplitViewStyle(.balanced)
        .sheet(isPresented: $showingAudioImport) {
            PhoneExternalAudioImportView { id in
                selection = id; showingRecorder = false; section = .overview; preferredColumn = .detail
            }
        }
        .task {
            guard !AppRuntime.isRunningTests else { return }
            engine.recoverAfterLaunch()
            if ownsCapture || engine.recoverableDraft != nil { showingRecorder = true }
        }
        .onChange(of: engine.isCapturing) { _, capturing in
            if capturing { showingRecorder = true }
        }
        .sheet(isPresented: $showingSettings) {
            SettingsView().overlay(alignment: .topTrailing) {
                Button("Fechar", systemImage: "xmark") { showingSettings = false }
                    .labelStyle(.iconOnly).buttonStyle(.bordered).padding()
            }
        }
        .recordingDeletionAlert(presentation: $deletion) { id in
            Task {
                if selection == id { selection = nil; preferredColumn = .sidebar }
                await Task.yield()
                do {
                    try await cloud.deleteRecording(id: id, in: context, enabled: syncEnabled)
                    if selection == id { selection = nil }
                } catch { deletion = .failure(error.localizedDescription) }
            }
        }
        .task(id: MeetingReviewNavigation.shared.revision) {
            let navigation = MeetingReviewNavigation.shared
            guard navigation.pending, !ownsCapture else { return }
            search = ""
            let candidates = recordings.filter { !cloud.deletedRecordingIDs.contains($0.id) }
            let target = candidates.first { MeetingVersionSelection.resolve($0).analysis != nil } ?? candidates.first
            selection = target?.id
            section = .results
            showingRecorder = false
            preferredColumn = .detail
            navigation.targetRecordingID = target?.id
            navigation.pending = false
        }
    }

    private func requestDeletion(_ recording: LibraryRowSnapshot) {
        deletion = .confirmation(.init(id: recording.id, title: recording.title))
    }
}
