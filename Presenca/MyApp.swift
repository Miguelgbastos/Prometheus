import SwiftUI
import SwiftData

nonisolated enum AppRuntime {
    static var isRunningTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }
    static func cloudTransport() -> any PhoneCloudRecordingTransport {
        // O host XCTest não tem uma sessão iCloud da pessoa. Criar CKContainer
        // durante App.init pode abortar ANTES de o runner conectar. Testes de
        // sync injetam seus próprios transports; o host nunca acessa a nuvem.
        if isRunningTests { return TestHostCloudTransport() }
        return CloudRecordingTransport()
    }
}

nonisolated private struct TestHostCloudTransport: PhoneCloudRecordingTransport {
    func upload(_ plan: CloudRecordingTransferPlan) async throws { throw URLError(.notConnectedToInternet) }
    func uploadMetadata(_ envelope: CloudRecordingEnvelope) async throws { throw URLError(.notConnectedToInternet) }
    func macRefinement(for id: UUID) async throws -> CloudMacRefinement? { nil }
    func macSpeakerEdits(for id: UUID) async throws -> CloudMacSpeakerEdits? { nil }
    func macTranscription(for id: UUID) async throws -> CloudMacTranscription? { nil }
    func isDeleted(_ id: UUID) async throws -> Bool { false }
    func delete(_ entry: RecordingDeletionEntry) async throws { throw URLError(.notConnectedToInternet) }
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
        _cloudSync = State(initialValue: CloudRecordingSyncCoordinator(transport: AppRuntime.cloudTransport(),
            isProcessing: { coordinator.isProcessingRecording($0) }))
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
