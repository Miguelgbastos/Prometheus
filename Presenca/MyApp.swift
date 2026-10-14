import SwiftUI
import SwiftData

nonisolated enum AppRuntime {
    static var isRunningTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }
}

@main
struct PrometheusApp: App {
    private let modelContainer: ModelContainer
    @State private var processing: ProcessingCoordinator

    init() {
        let coordinator = ProcessingCoordinator()
        _processing = State(initialValue: coordinator)
        if !AppRuntime.isRunningTests {
            TranscriptionTemporaryFileCleanup.cleanupOrphans()
            TranscriptionBackgroundTaskManager.shared.registerAutomaticHandler()
        }
        do {
            let container = try ModelContainer(for:
                Recording.self,
                AudioAsset.self,
                Transcript.self,
                TranscriptSegment.self,
                Speaker.self,
                MeetingAnalysis.self,
                AnalysisItem.self,
                ProcessingJob.self,
                ProcessingResult.self
            )
            modelContainer = container
            if !AppRuntime.isRunningTests {
                TranscriptionBackgroundTaskManager.shared.configure(
                    modelContainer: container,
                    coordinator: coordinator
                )
            }
        } catch {
            fatalError("Não foi possível preparar a biblioteca local: \(error.localizedDescription)")
        }
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(processing)
        }
        .modelContainer(modelContainer)
    }
}
