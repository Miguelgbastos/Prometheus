import Foundation
import SwiftData
import Testing
@testable import Prometheus

@MainActor private final class BootstrapFailureProbe {
    var unlocked = false
    var fail = true
    var attempts = 0
}

@MainActor struct LibraryBootstrapRecoveryTests {
    @Test func lockedDeviceDoesNotCreateTemporaryLibrary() {
        let probe = BootstrapFailureProbe()
        let library = LocalLibraryBootstrap(protectedDataAvailable: { probe.unlocked }, persistentFactory: {
            probe.attempts += 1; throw CocoaError(.fileReadNoPermission)
        })
        #expect(library.modelContainer == nil && !library.isReady)
        #expect(library.state == .awaitingDeviceUnlock && probe.attempts == 0)
        probe.unlocked = true
        library.refreshPersistentStore()
        #expect(library.state == .unavailable && probe.attempts == 1)
        #expect(library.modelContainer == nil && library.unavailableMessage != nil)
    }
    @Test func failedSchemaCanRetryWithoutTrapOrBlankLibrary() throws {
        let container = try ModelContainer(for: Recording.self, AudioAsset.self, Transcript.self, TranscriptSegment.self,
            Speaker.self, MeetingAnalysis.self, AnalysisItem.self, ProcessingJob.self, ProcessingResult.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        let probe = BootstrapFailureProbe()
        let library = LocalLibraryBootstrap(protectedDataAvailable: { true }, persistentFactory: {
            probe.attempts += 1
            if probe.fail { throw CocoaError(.coderInvalidValue) }
            return container
        })
        #expect(library.state == .unavailable && library.modelContainer == nil)
        probe.fail = false; library.refreshPersistentStore()
        #expect(library.isReady && library.modelContainer === container && library.revision == 1)
        library.refreshPersistentStore()
        #expect(probe.attempts == 2)
    }
}
