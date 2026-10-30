import Foundation

nonisolated enum PlaybackSessionReleasePolicy {
    static func shouldRelease(ownsPlayer: Bool, captureActive: Bool) -> Bool {
        ownsPlayer && !captureActive
    }
}
