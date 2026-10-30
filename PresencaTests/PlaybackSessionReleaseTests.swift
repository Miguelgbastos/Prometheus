import Testing
@testable import Prometheus

struct PlaybackSessionReleaseTests {
    @Test func leavingAnIdleDetailNeverDeactivatesTheAudioSession() {
        #expect(!PlaybackSessionReleasePolicy.shouldRelease(ownsPlayer: false, captureActive: false))
    }
    @Test func aRecordingKeepsItsSessionEvenWhenAnOldPlayerIsReleased() {
        #expect(!PlaybackSessionReleasePolicy.shouldRelease(ownsPlayer: true, captureActive: true))
        #expect(!PlaybackSessionReleasePolicy.shouldRelease(ownsPlayer: false, captureActive: true))
    }
    @Test func aPlayerCanReleaseItsSessionAfterPlaybackWithoutCapture() {
        #expect(PlaybackSessionReleasePolicy.shouldRelease(ownsPlayer: true, captureActive: false))
    }
}
