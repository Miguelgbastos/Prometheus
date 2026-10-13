import SwiftUI
import SwiftData

@main
struct PrometheusApp: App {
    private let modelContainer: ModelContainer

    init() {
        do {
            modelContainer = try ModelContainer(for:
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
        } catch {
            fatalError("Não foi possível preparar a biblioteca local: \(error.localizedDescription)")
        }
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
        .modelContainer(modelContainer)
    }
}
