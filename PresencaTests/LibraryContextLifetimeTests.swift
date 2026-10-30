import Observation
import SwiftData
import SwiftUI
import UIKit
import XCTest
@testable import Prometheus

@MainActor @Observable private final class LibraryContextProbeState {
    var received: ModelContext?
}

private struct LibraryContextProbe: View {
    @Environment(\.modelContext) private var context
    let state: LibraryContextProbeState
    var body: some View { Text("Biblioteca sintética").task { state.received = context } }
}

@MainActor final class LibraryContextLifetimeTests: XCTestCase {
    private func container() throws -> ModelContainer {
        try ModelContainer(for: Recording.self, AudioAsset.self, Transcript.self, TranscriptSegment.self,
            Speaker.self, MeetingAnalysis.self, AnalysisItem.self, ProcessingJob.self, ProcessingResult.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
    }

    func testBackgroundHandlerOwnsContainerInsteadOfOnlyContext() throws {
        var owner: ModelContainer? = try container()
        weak var weakOwner = owner
        let manager = TranscriptionBackgroundTaskManager()
        manager.configure(modelContainer: owner!, coordinator: ProcessingCoordinator())
        owner = nil
        XCTAssertNotNil(weakOwner, "O handler deve manter o container vivo, não apenas seu contexto fraco")
        // Sem registrar/executar BGTask, abrir microfone ou consultar iCloud.
        withExtendedLifetime(manager) {}
    }

    func testLibraryScopeReplacesTemporaryEnvironmentWithOwnedMainContext() async throws {
        let scene = try await NativeAlertTestScene.connected()
        let previous = scene.keyWindow
        let temporary = try container()
        var owner: ModelContainer? = try container()
        weak var weakOwner = owner
        let expected = ObjectIdentifier(owner!)
        let probe = LibraryContextProbeState()
        let host = UIHostingController(rootView:
            LocalLibraryContextScope(container: owner!) { LibraryContextProbe(state: probe) }
                .modelContainer(temporary))
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host; window.makeKeyAndVisible()
        defer { window.isHidden = true; previous?.makeKeyAndVisible() }
        owner = nil
        for _ in 0..<50 where probe.received == nil { try await Task.sleep(for: .milliseconds(20)) }
        let received = try XCTUnwrap(probe.received)
        XCTAssertNotNil(weakOwner)
        XCTAssertEqual(ObjectIdentifier(received.container), expected)
        XCTAssertTrue(received === received.container.mainContext)
        XCTAssertFalse(received === temporary.mainContext)
        XCTAssertEqual(try received.fetchCount(FetchDescriptor<Recording>()), 0)
    }
}
