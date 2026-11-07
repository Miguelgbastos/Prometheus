import Foundation

/// Formatação compartilhada pela leitura e pela cópia exportada.
nonisolated func formattedDuration(_ duration: TimeInterval) -> String {
    guard duration.isFinite else { return "0:00" }
    let seconds = Int(min(max(0, duration.rounded()), Double(Int.max / 2)))
    let hours = seconds / 3_600
    let minutes = (seconds % 3_600) / 60
    return hours > 0
        ? String(format: "%d:%02d:%02d", hours, minutes, seconds % 60)
        : String(format: "%d:%02d", minutes, seconds % 60)
}

/// Contrato portátil entre o iPhone e o Mac. Ele não contém paths de sandbox
/// nem permite que o Mac altere a cópia original que foi enviada pelo iPhone.
nonisolated struct CloudRecordingEnvelope: Codable, Sendable, Equatable, Identifiable {
    static let currentSchemaVersion = 3

    let schemaVersion: Int
    let recordingID: UUID
    var title: String
    let createdAt: Date
    let startedAt: Date?
    let endedAt: Date?
    let duration: TimeInterval
    let state: String
    var notes: String
    let languageIdentifier: String?
    let captureSessionID: UUID?
    let audio: CloudAudioDescriptor
    let transcript: CloudTranscript?
    let speakers: [CloudSpeaker]?
    let analysis: CloudMeetingAnalysis?
    var analysisSourceTranscriptID: UUID? = nil
    var originDevice: String? = nil
    var macWorkRequest: CloudMacWorkRequest? = nil
    var timeZoneIdentifier: String? = nil
    var restoredTransferData: Data? = nil

    /// Legados continuam legíveis, mas um resumo sem origem verificável não
    /// aparece na tela, busca ou exportação. O próximo sync do iPhone publica v3.
    var analysisForCurrentTranscript: CloudMeetingAnalysis? {
        guard schemaVersion == Self.currentSchemaVersion, let transcript,
              analysisSourceTranscriptID == transcript.id, let analysis,
              analysis.isValid(for: transcript, duration: duration) else { return nil }
        return analysis
    }

    var id: UUID { recordingID }
}

nonisolated struct CloudTranscript: Codable, Sendable, Equatable {
    let id: UUID
    let languageIdentifier: String
    let engine: String
    let engineVersion: String
    let text: String
    let segments: [CloudTranscriptSegment]
}

nonisolated struct CloudTranscriptSegment: Codable, Sendable, Equatable, Identifiable {
    let id: UUID
    let startTime: TimeInterval
    let endTime: TimeInterval
    let text: String
    let speakerID: UUID?
    let confidence: Double?
}

nonisolated struct CloudSpeaker: Codable, Sendable, Equatable, Identifiable {
    let id: UUID
    let displayName: String
    let localLabel: String
    let manuallyAdjusted: Bool
}

nonisolated struct CloudMeetingAnalysis: Codable, Sendable, Equatable, Identifiable {
    let id: UUID
    let summary: String
    let items: [CloudAnalysisItem]
    var configuration: MeetingAnalysisConfiguration? = nil

    func isValid(for transcript: CloudTranscript, duration: TimeInterval) -> Bool {
        (configuration?.isValid ?? true) && MeetingSummaryQualityPolicy.isUsable(summary) && hasValidItems(for: transcript, duration: duration)
    }

    func hasValidItems(for transcript: CloudTranscript, duration: TimeInterval) -> Bool {
        guard configuration?.isValid ?? true, duration.isFinite, duration > 0,
              items.count <= 100, Set(items.map(\.id)).count == items.count else { return false }
        let anchors = Set(transcript.segments.map(\.startTime).filter { $0.isFinite && $0 >= 0 && $0 <= duration })
        // Uma única projeção por análise, em vez de uma cópia por item.
        // Grupos acústicos editáveis não mudam as palavras e seus tempos.
        let evidence: [MeetingAnalysisPrompt.Entry] = transcript.segments.map {
            .init(timestamp: $0.startTime, text: $0.text, endTime: $0.endTime, speakerID: nil)
        }
        return items.allSatisfy { item in
            if let organizer = item.organizer {
                guard organizer.matchesEvidence(timestamp: item.sourceTimestamp, entries: evidence) else { return false }
            }
            guard ["keyPoint", "topic", "decision", "actionItem", "followUp"].contains(item.kind),
                  !item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  item.dueDate.map({ $0.timeIntervalSince1970.isFinite }) ?? true else { return false }
            if let time = item.sourceTimestamp { return time.isFinite && anchors.contains(time) }
            return item.kind == "keyPoint" || item.kind == "topic"
        }
    }
}

nonisolated struct CloudAnalysisItem: Codable, Sendable, Equatable, Identifiable {
    let id: UUID
    let kind: String
    let text: String
    let sourceTimestamp: TimeInterval?
    let assignee: String?
    let dueDate: Date?
    var organizer: MeetingOrganizerMetadata? = nil
}

/// Resultado produzido explicitamente no Mac. O identificador da transcrição
/// impede que ele seja aplicado no iPhone caso a reunião tenha sido
/// reprocessada nesse intervalo.
nonisolated struct CloudMacRefinement: Codable, Sendable, Equatable, Identifiable {
    static let currentSchemaVersion = 1

    let schemaVersion: Int
    let id: UUID
    let recordingID: UUID
    let sourceTranscriptID: UUID
    let createdAt: Date
    let profileRaw: String
    let analysis: CloudMeetingAnalysis
    let engineVersion: String

    func isValid(for recordingID: UUID, transcript: CloudTranscript, duration: TimeInterval) -> Bool {
        schemaVersion == Self.currentSchemaVersion && self.recordingID == recordingID
            && sourceTranscriptID == transcript.id && createdAt.timeIntervalSince1970.isFinite
            && ["efficient", "balanced", "quality"].contains(profileRaw)
            && !engineVersion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && analysis.isValid(for: transcript, duration: duration)
    }
}

/// Alteração limitada a nomes já existentes. Não cria, remove, mescla nem
/// reatribui falas; por isso nunca altera a diarização ou a transcrição.
nonisolated struct CloudMacSpeakerEdits: Codable, Sendable, Equatable, Identifiable {
    static let currentSchemaVersion = 1

    let schemaVersion: Int
    let id: UUID
    let recordingID: UUID
    let sourceTranscriptID: UUID
    let createdAt: Date
    let edits: [CloudSpeakerNameEdit]
}

nonisolated struct CloudSpeakerNameEdit: Codable, Sendable, Equatable, Identifiable {
    let speakerID: UUID
    let displayName: String

    var id: UUID { speakerID }
}

nonisolated struct CloudAudioDescriptor: Codable, Sendable, Equatable {
    let format: String
    let totalBytes: Int64
    let duration: TimeInterval
    let checksum: String?
    let artifacts: [CloudAudioArtifact]
}

nonisolated struct CloudAudioArtifact: Codable, Sendable, Equatable, Identifiable {
    let remoteName: String
    let checksum: String?
    let byteCount: Int64

    var id: String { remoteName }
}

extension JSONDecoder {
    nonisolated static let prometheusCloudDecoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}

extension JSONEncoder {
    nonisolated static let prometheusCloudEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()
}
