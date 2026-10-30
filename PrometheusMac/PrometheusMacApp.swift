import SwiftUI

@main
struct PrometheusMacApp: App {
    @NSApplicationDelegateAdaptor(MacRecordingAppDelegate.self) private var appDelegate
    @State private var library: CloudLibraryViewModel
    @State private var recording = MacRecordingController()
    @State private var transcription = MacTranscriptionCoordinator()
    @State private var automatic = MacAutomaticProcessingCoordinator(enricher: MacAutomaticEnrichmentEngine())
    #if DEBUG
    private var readingPreview: MacReadingPreview?
    #endif

    init() {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-previewReading") || ProcessInfo.processInfo.arguments.contains("-previewMetadataConflict") {
            let preview = MacReadingPreview()
            readingPreview = preview
            _library = State(initialValue: preview.library)
            _transcription = State(initialValue: preview.transcription)
            _recording = State(initialValue: preview.recording)
            return
        }
        if ProcessInfo.processInfo.arguments.contains("-validateOffline") || ProcessInfo.processInfo.arguments.contains("-validateMacSpeech") || ProcessInfo.processInfo.arguments.contains("-validateCloudRoundTrip") || ProcessInfo.processInfo.arguments.contains("-validateMacSummary") {
            _library = State(initialValue: CloudLibraryViewModel(importer: OfflineValidationTransport()))
            return
        }
        #endif
        _library = State(initialValue: CloudLibraryViewModel(syncEnabled: UserDefaults.standard.object(forKey: "macCloudSyncEnabled") as? Bool ?? true))
    }

    var body: some Scene {
        WindowGroup {
            CloudLibraryView(library: library, recording: recording, transcription: transcription, automatic: automatic)
                .task {
                    appDelegate.recording = recording
                    MacRecordingIntentActions.recording = recording
                    let appLibrary = library
                    MacRecordingIntentActions.libraryReady = { [weak appLibrary] in appLibrary?.isCaptureLibraryReady == true }
                    let captureController = recording
                    library.captureIsActive = { [weak captureController] in
                        guard let captureController else { return false }
                        return captureController.state == .recording || captureController.state == .paused || captureController.state == .requestingPermission
                    }
                    recording.onSaved = { _ in
                        await library.reloadLocalRecordings()
                        Task { await library.publishLocalRecordings() }
                    }
                    #if DEBUG
                    if ProcessInfo.processInfo.arguments.contains("-validateMacSummary") {
                        await MacCloudRoundTripValidation.runSummary()
                        return
                    }
                    if ProcessInfo.processInfo.arguments.contains("-validateCloudRoundTrip") {
                        await MacCloudRoundTripValidation.run()
                        return
                    }
                    if let readingPreview { try? await readingPreview.prepare() }
                    if ProcessInfo.processInfo.arguments.contains("-validateMacSpeech") {
                        await MacSpeechSandboxValidation.run()
                        return
                    }
                    #endif
                    await library.enableLocalRecordings()
                    await library.refresh()
                    automatic.tick(library: library, transcription: transcription)
                }
                .frame(minWidth: 940, minHeight: 620)
                .preferredColorScheme(validationColorScheme)
        }
        .defaultSize(width: 1_280, height: 780)
        .windowToolbarStyle(.unified)
        Settings { MacSettingsView(library: library, recording: recording, transcription: transcription) }
    }

    /// Permite conferir os materiais sem alterar a aparência global do Mac.
    /// A distribuição normal sempre segue a preferência do sistema.
    private var validationColorScheme: ColorScheme? {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-previewLight") { return .light }
        if ProcessInfo.processInfo.arguments.contains("-previewDark") { return .dark }
        #endif
        return nil
    }
}
