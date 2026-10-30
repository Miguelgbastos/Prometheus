import Foundation
import CryptoKit

nonisolated enum MacAutomaticStep: String, Sendable {
    case verifying = "Verificando progresso salvo"
    case downloading = "Recebendo áudio original"
    case transcribing = "Transcrevendo no Mac"
    case enriching = "Completando resumo e falantes"
    case summary = "Gerando resumo e sugestões"
    case speakers = "Identificando falantes"
    case publishing = "Enviando resultado ao iCloud"
    case initialDelivered = "Transcrição enviada"
    case completed = "Resultado refinado salvo"
    case waiting = "Processamento aguardando"
    case retry = "Nova tentativa pendente"
}

nonisolated protocol MacAutomaticEnriching: Sendable {
    func enrich(envelope: CloudRecordingEnvelope, url: URL, store: MacTranscriptionStore,
                profile: MacRefinementProfile) async throws -> CloudMacTranscription
    func enrich(envelope: CloudRecordingEnvelope, url: URL, store: MacTranscriptionStore,
                profile: MacRefinementProfile,
                progress: @escaping @Sendable (MacAutomaticStep) async -> Void) async throws -> CloudMacTranscription
}

extension MacAutomaticEnriching {
    func enrich(envelope: CloudRecordingEnvelope, url: URL, store: MacTranscriptionStore,
                profile: MacRefinementProfile,
                progress: @escaping @Sendable (MacAutomaticStep) async -> Void) async throws -> CloudMacTranscription {
        await progress(.enriching)
        return try await enrich(envelope: envelope, url: url, store: store, profile: profile)
    }
}

/// Uma versão alternativa, nunca uma substituição da transcrição do iPhone.
/// O vínculo inclui o áudio imutável e a versão de origem, inclusive nil.
nonisolated struct CloudMacTranscription: Codable, Sendable, Equatable, Identifiable {
    static let currentSchemaVersion = 3
    static let maximumPayloadBytes = 32 * 1_024 * 1_024
    let schemaVersion: Int
    let recordingID: UUID
    let sourceTranscriptID: UUID?
    let sourceAudio: CloudAudioDescriptor
    let createdAt: Date
    let transcript: CloudTranscript
    var analysis: CloudMeetingAnalysis? = nil
    /// Apenas nomes e IDs de grupos desta versão; nunca perfis acústicos.
    var speakers: [CloudSpeaker]? = nil
    var id: UUID { transcript.id }
    var revisionID: UUID {
        guard schemaVersion >= 3 else { return analysis?.id ?? transcript.id }
        let analysisRevision = analysis?.id.uuidString ?? "plain"
        return Self.contentID(Data("\(transcript.id.uuidString)|\(analysisRevision)".utf8))
    }

    static func contentID(_ data: Data) -> UUID {
        var bytes = Array(SHA256.hash(data: data).prefix(16))
        bytes[6] = (bytes[6] & 0x0f) | 0x80
        bytes[8] = (bytes[8] & 0x3f) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    func hasOriginalContent(_ original: CloudTranscript) -> Bool {
        transcript.languageIdentifier == original.languageIdentifier && transcript.engine == original.engine
            && transcript.engineVersion == original.engineVersion && transcript.text == original.text
            && transcript.segments.count == original.segments.count
            && zip(transcript.segments, original.segments).allSatisfy { value, source in
                value.id == source.id && value.startTime == source.startTime && value.endTime == source.endTime
                    && value.text == source.text && value.confidence == source.confidence
            }
    }

    func speakerName(for id: UUID?) -> String? {
        guard let id, let speaker = speakers?.first(where: { $0.id == id }) else { return nil }
        let name = speaker.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? speaker.localLabel : name
    }

    func isValid(for recordingID: UUID, audio: CloudAudioDescriptor, transcriptID: UUID?) -> Bool {
        guard (1...Self.currentSchemaVersion).contains(schemaVersion), self.recordingID == recordingID,
              sourceTranscriptID == transcriptID, sourceAudio == audio,
              audio.duration.isFinite, audio.duration > 0, audio.duration <= 604_800,
              !transcript.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !transcript.segments.isEmpty, transcript.segments.count <= 250_000,
              Set(transcript.segments.map(\.id)).count == transcript.segments.count else { return false }
        var previous: TimeInterval = 0
        let groups = speakers ?? []
        guard (schemaVersion >= 3 ? speakers != nil : speakers == nil),
              groups.count <= 1_024, Set(groups.map(\.id)).count == groups.count,
              groups.allSatisfy({
                  $0.displayName.count <= 80 && $0.localLabel.count <= 80
                      && !$0.localLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
              }) else { return false }
        let knownSpeakers = Set(groups.map(\.id))
        for segment in transcript.segments {
            guard segment.startTime.isFinite, segment.endTime.isFinite,
                  segment.startTime >= previous, segment.endTime >= segment.startTime,
                  segment.endTime <= audio.duration + 2,
                  segment.speakerID.map({ schemaVersion >= 3 && knownSpeakers.contains($0) }) ?? true,
                  segment.confidence.map({ $0.isFinite && (0...1).contains($0) }) ?? true else { return false }
            previous = segment.startTime
        }
        guard let analysis else { return true }
        return schemaVersion >= 2 && analysis.isValid(for: transcript, duration: audio.duration)
    }
}
