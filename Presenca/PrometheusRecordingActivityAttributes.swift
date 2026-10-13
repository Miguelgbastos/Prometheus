import ActivityKit
import Foundation

/// Dados mínimos que o app e a extensão compartilham para representar uma
/// gravação em andamento. Não inclui áudio, título de reunião ou transcrição.
nonisolated struct PrometheusRecordingActivityAttributes: ActivityAttributes {
    nonisolated struct ContentState: Codable, Hashable {
        var phase: Phase
        var elapsed: TimeInterval
        var timerStart: Date?
    }

    nonisolated enum Phase: String, Codable, Hashable {
        case recording
        case paused
        case interrupted
    }

    let sessionID: UUID
}
