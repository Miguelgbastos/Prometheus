import SwiftUI
import SwiftData

nonisolated enum AppRuntime {
    static var isRunningTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }
}

@main
struct PrometheusApp: App {
    @State private var processing: ProcessingCoordinator
    @State private var recordingEngine: RecordingEngine
    @State private var library: LocalLibraryBootstrap
    @State private var cloudSync: CloudRecordingSyncCoordinator

    init() {
        let coordinator = ProcessingCoordinator()
        _processing = State(initialValue: coordinator)
        _recordingEngine = State(initialValue: RecordingEngine())
        let localLibrary = LocalLibraryBootstrap()
        _library = State(initialValue: localLibrary)
        _cloudSync = State(initialValue: CloudRecordingSyncCoordinator(isProcessing: { coordinator.isProcessingRecording($0) }))
        // Em um launch normal isso ainda ocorre no bootstrap do app. Se o
        // iPhone acabou de reiniciar e os dados estiverem protegidos, a raiz
        // tentará novamente após o primeiro desbloqueio, sem fatalError.
        localLibrary.configureBackgroundProcessing(coordinator: coordinator)
    }

    var body: some Scene {
        WindowGroup {
            PrometheusRootView()
                .environment(processing)
                .environment(recordingEngine)
                .environment(library)
                .environment(cloudSync)
        }
    }
}
