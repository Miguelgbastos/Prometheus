import SwiftUI
import SwiftData

struct ContentView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @Environment(ProcessingCoordinator.self) private var processing
    @Environment(RecordingEngine.self) private var recordingEngine
    @Query private var recordings: [Recording]
    @State private var capabilities = DeviceCapabilityService()
    @State private var resources = ResourceMonitor()
    @AppStorage("processingSchedule") private var scheduleRaw = ProcessingSchedule.automatic.rawValue
    @AppStorage("deferBelowTwentyPercent") private var deferBelowTwentyPercent = true
    @AppStorage("transcriptionLocale") private var transcriptionLocaleIdentifier = "pt-BR"

    var body: some View {
        TabView {
            RecordView()
                .tabItem { Label("Gravar", systemImage: "record.circle") }

            LibraryView()
                .tabItem { Label("Biblioteca", systemImage: "books.vertical") }

            SearchView()
                .tabItem { Label("Buscar", systemImage: "magnifyingglass") }

            SettingsView()
                .tabItem { Label("Ajustes", systemImage: "gearshape") }
        }
        .task(id: processing.pendingWorkRevision) {
            await recoverAndResumePendingProcessing()
        }
        .onChange(of: recordings.map(\.id)) { _, _ in
            Task {
                await recoverAndResumePendingProcessing()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            Task {
                await recoverAndResumePendingProcessing()
            }
        }
    }

    private func recoverAndResumePendingProcessing() async {
        guard !AppRuntime.isRunningTests else { return }
        // Uma gravação local tem precedência total. Evita que uma tarefa de
        // transcrição iniciada anteriormente concorra por CPU/áudio, e impede
        // que o scheduler acorde o app para processar enquanto há captura.
        let activeCapture = recordingEngine.isCapturing || RecordingRecoveryManager.hasActiveCapture
        guard RecordingPriorityPolicy.allowsProcessing(activeCapture: activeCapture) else { return }
        resources.refresh()
        // Mantém o idioma pronto antes de haver uma reunião para processar.
        // Isso evita que o primeiro job dependa de o usuário abrir Ajustes.
        await capabilities.prepareSpeechAssets(
            preferredLocale: selectedTranscriptionLocale
        )

        for recording in recordings {
            _ = RecordingFileManager.reconcileAudioLocation(for: recording, in: modelContext)
            _ = RecordingFileManager.reconcileDuration(for: recording, in: modelContext)
            processing.refreshFallbacks(for: recording, in: modelContext)
            processing.restoreInitialResultIfNeeded(for: recording, in: modelContext)
        }
        if processingPolicy.schedule != .manual,
           recordings.contains(where: { recording in
               recording.processingJobs.contains {
                   $0.state != .completed && $0.state != .waitingForMac
               }
           }) {
            TranscriptionBackgroundTaskManager.shared.scheduleAutomaticProcessing(
                for: processingPolicy.schedule
            )
        }
        await processing.runPendingWork(
            recordings: recordings,
            in: modelContext,
            policy: processingPolicy,
            resources: resources.processingSnapshot,
            locale: selectedTranscriptionLocale
        )
    }

    private var processingPolicy: ProcessingPolicyConfiguration {
        ProcessingPolicyConfiguration(
            schedule: ProcessingSchedule(rawValue: scheduleRaw) ?? .automatic,
            deferBelowTwentyPercent: deferBelowTwentyPercent
        )
    }

    private var selectedTranscriptionLocale: Locale? {
        transcriptionLocaleIdentifier == "automatic"
            ? nil
            : Locale(identifier: transcriptionLocaleIdentifier)
    }
}

#Preview {
    ContentView()
        .modelContainer(for: [Recording.self, AudioAsset.self, Transcript.self, TranscriptSegment.self, Speaker.self, MeetingAnalysis.self, AnalysisItem.self, ProcessingJob.self, ProcessingResult.self], inMemory: true)
        .environment(ProcessingCoordinator())
        .environment(RecordingEngine())
}
