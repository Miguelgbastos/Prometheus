import SwiftUI
import SwiftData
import UIKit

struct ContentView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @Environment(ProcessingCoordinator.self) private var processing
    @Environment(RecordingEngine.self) private var recordingEngine
    @Environment(CloudRecordingSyncCoordinator.self) private var cloudSync
    @Query private var recordings: [Recording]
    @State private var capabilities = DeviceCapabilityService()
    @State private var resources = ResourceMonitor()
    @AppStorage("processingSchedule") private var scheduleRaw = ProcessingSchedule.automatic.rawValue
    @AppStorage("deferBelowTwentyPercent") private var deferBelowTwentyPercent = true
    @AppStorage("transcriptionLocale") private var transcriptionLocaleIdentifier = "pt-BR"
    @AppStorage("cloudSyncEnabled") private var cloudSyncEnabled = true
    @State private var selectedTab = 0

    var body: some View {
        Group {
            if UIDevice.current.userInterfaceIdiom == .pad {
                TabletLibraryView()
            } else {
                phoneTabs
            }
        }
        .task(id: MeetingReviewNavigation.shared.revision) {
            if MeetingReviewNavigation.shared.pending { selectedTab = 1 }
        }
        .task(id: processing.pendingWorkRevision) {
            await recoverAndResumePendingProcessing()
        }
        // Enquanto o app está aberto, procura de forma leve por resultados
        // refinados e gravações criadas no Mac. Capturas novas são recebidas
        // com original verificado; originais já presentes não são baixados.
        .task(id: "cloud-sync-\(cloudSyncEnabled)-\(scenePhase == .active)") {
            guard cloudSyncEnabled, scenePhase == .active else { return }
            while !Task.isCancelled {
                await cloudSync.syncPending(
                    recordings: recordings,
                    in: modelContext,
                    enabled: cloudSyncEnabled
                )
                try? await Task.sleep(for: .seconds(60))
            }
        }
        .task(id: "global-preferences-\(cloudSyncEnabled)-\(scenePhase == .active)") {
            guard cloudSyncEnabled, scenePhase == .active, !AppRuntime.isRunningTests else { return }
            while !Task.isCancelled {
                await UserSettingsStore.shared.synchronize(enabled: cloudSyncEnabled)
                try? await Task.sleep(for: .seconds(60))
            }
        }
        // O prazo é local e não depende de iCloud ativo/disponível. Continua
        // sendo oportunista em primeiro plano, nunca um despertador do iOS.
        .task(id: "mac-fallback-\(scenePhase == .active)") {
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                if recordings.contains(where: { $0.processingJobs.contains(where: {
                    $0.state == .waitingForMac && ($0.fallbackAfter ?? .distantFuture) <= Date()
                }) }) {
                    await recoverAndResumePendingProcessing()
                }
                try? await Task.sleep(for: .seconds(30))
            }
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

    private var phoneTabs: some View {
        TabView(selection: $selectedTab) {
            RecordView()
                .tabItem { Label("Gravar", systemImage: "record.circle") }.tag(0)
            LibraryView()
                .tabItem { Label("Biblioteca", systemImage: "books.vertical") }.tag(1)
            SearchView()
                .tabItem { Label("Buscar", systemImage: "magnifyingglass") }.tag(2)
            SettingsView()
                .tabItem { Label("Ajustes", systemImage: "gearshape") }.tag(3)
        }
    }

    private func recoverAndResumePendingProcessing() async {
        guard !AppRuntime.isRunningTests else { return }
        do { try await cloudSync.applyPendingLocalDeletions(in: modelContext) }
        catch { return } // Não reinicia jobs cuja exclusão está pendente/corrompida.
        let recordings = recordings.filter { $0.modelContext != nil && !cloudSync.deletedRecordingIDs.contains($0.id) }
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
        await cloudSync.syncPending(
            recordings: recordings,
            in: modelContext,
            enabled: cloudSyncEnabled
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
        .environment(CloudRecordingSyncCoordinator())
}
