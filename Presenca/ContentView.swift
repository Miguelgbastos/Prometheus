import SwiftUI
import SwiftData

struct ContentView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @Query private var recordings: [Recording]
    @State private var capabilities = DeviceCapabilityService()
    @State private var processing = ProcessingCoordinator()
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
        .environment(processing)
        .task {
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
        resources.refresh()
        await capabilities.refresh(preferredLocale: selectedTranscriptionLocale)

        for recording in recordings {
            _ = RecordingFileManager.reconcileAudioLocation(for: recording, in: modelContext)
            _ = RecordingFileManager.reconcileDuration(for: recording, in: modelContext)
            processing.refreshFallbacks(for: recording, in: modelContext)
            processing.restoreInitialResultIfNeeded(for: recording, in: modelContext)
            await processing.processQueuedLocalWorkIfNeeded(
                for: recording,
                in: modelContext,
                policy: processingPolicy,
                resources: resources.processingSnapshot,
                locale: selectedTranscriptionLocale
            )
        }
    }

    private var processingPolicy: ProcessingPolicyConfiguration {
        ProcessingPolicyConfiguration(
            schedule: ProcessingSchedule(rawValue: scheduleRaw) ?? .automatic,
            deferBelowTwentyPercent: deferBelowTwentyPercent
        )
    }

    private var selectedTranscriptionLocale: Locale? {
        Locale(identifier: transcriptionLocaleIdentifier == "automatic" ? "pt-BR" : transcriptionLocaleIdentifier)
    }
}

#Preview {
    ContentView()
        .modelContainer(for: [Recording.self, AudioAsset.self, Transcript.self, TranscriptSegment.self, Speaker.self, MeetingAnalysis.self, AnalysisItem.self, ProcessingJob.self, ProcessingResult.self], inMemory: true)
}
