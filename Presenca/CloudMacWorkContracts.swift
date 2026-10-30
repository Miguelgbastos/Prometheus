import CryptoKit
import Foundation

/// Agendas autorizadas para o primeiro STT delegado. Manual e valores
/// futuros não se tornam execução automática por interpretação permissiva.
nonisolated enum CloudMacWorkSchedule: String, CaseIterable, Sendable {
    case automatic, whenCharging, wifiAndCharging

    func permits(externalPower: Bool, wifi: Bool) -> Bool {
        switch self {
        case .automatic: true
        case .whenCharging: externalPower
        case .wifiAndCharging: externalPower && wifi
        }
    }
}

nonisolated struct CloudMacWorkRequest: Codable, Equatable, Sendable {
    var schemaVersion = 1
    let id: UUID
    let requestedAt: Date
    let fallbackAt: Date
    let profile: String
    let schedule: String
    var languageIdentifier: String? = nil
}

nonisolated extension CloudRecordingEnvelope {
    /// Inventário auxiliar para exclusão, sem depender do leitor de backups.
    /// Nomes viram IDs de filhos deste pai, nunca paths locais.
    var restoredArtifactNames: [String] {
        guard let data = restoredTransferData, data.count <= 512 * 1_024,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["schemaVersion"] as? Int == 1 else { return [] }
        let parts = object["parts"] as? [[String: Any]] ?? []
        guard parts.count <= 1_001 else { return [] }
        let values = parts + ((object["document"] as? [String: Any]).map { [$0] } ?? [])
        return values.compactMap { $0["remoteName"] as? String }.filter { $0.utf8.count <= 1_024 }
    }
    var analysisContext: MeetingAnalysisContext? {
        guard let timeZoneIdentifier else { return nil }
        let value = MeetingAnalysisContext(recordedAt: startedAt ?? createdAt, timeZoneIdentifier: timeZoneIdentifier)
        return value.isValid ? value : nil
    }
    /// Segunda fase independente do prazo do STT. O pedido explícito continua
    /// necessário; texto/áudio entram na identidade, título e notas não.
    func enrichmentWorkKey() -> UUID? {
        guard let request = macWorkRequest, request.schemaVersion == 1,
              CloudMacWorkSchedule(rawValue: request.schedule) != nil,
              ["efficient", "balanced", "quality"].contains(request.profile),
              request.requestedAt.timeIntervalSince1970.isFinite,
              request.requestedAt <= Date().addingTimeInterval(30),
              request.languageIdentifier.map({ !$0.isEmpty && $0.utf8.count <= 80 }) ?? true,
              request.fallbackAt.timeIntervalSince1970.isFinite,
              request.fallbackAt > request.requestedAt,
              request.fallbackAt.timeIntervalSince(request.requestedAt) <= 1_802,
              audio.format == "m4a", duration.isFinite, duration > 0, duration <= 604_800,
              audio.duration == duration, audio.totalBytes > 0, audio.artifacts.count == 1,
              audio.artifacts[0].remoteName == "audio.m4a", audio.artifacts[0].byteCount == audio.totalBytes,
              let checksum = audio.artifacts[0].checksum, checksum.count == 64,
              checksum.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              transcript.map({ !$0.text.isEmpty && !$0.segments.isEmpty }) ?? true else { return nil }
        struct Input: Encodable {
            let phase = "enrichment-v1"
            let id: UUID
            let request: CloudMacWorkRequest
            let audio: CloudAudioDescriptor
            let transcript: CloudTranscript?
        }
        guard let data = try? JSONEncoder.prometheusCloudEncoder.encode(Input(
            id: recordingID, request: request, audio: audio, transcript: transcript)),
              data.count <= 32 * 1_024 * 1_024 else { return nil }
        var bytes = Array(SHA256.hash(data: data).prefix(16))
        bytes[6] = (bytes[6] & 0x0f) | 0x80; bytes[8] = (bytes[8] & 0x3f) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    func automaticWorkKey(now: Date) -> UUID? {
        guard let request = macWorkRequest, request.schemaVersion == 1,
              CloudMacWorkSchedule(rawValue: request.schedule) != nil, ["efficient", "balanced", "quality"].contains(request.profile),
              request.requestedAt.timeIntervalSince1970.isFinite, request.fallbackAt.timeIntervalSince1970.isFinite,
              request.fallbackAt > request.requestedAt,
              request.fallbackAt.timeIntervalSince(request.requestedAt) <= 1_802,
              request.requestedAt <= now.addingTimeInterval(30), now < request.fallbackAt,
              request.languageIdentifier.map({ !$0.isEmpty && $0.utf8.count <= 80 }) ?? true,
              transcript == nil, originDevice != "mac", audio.format == "m4a",
              duration.isFinite, duration > 0, duration <= 604_800,
              audio.duration == duration, audio.totalBytes > 0, audio.artifacts.count == 1,
              audio.artifacts[0].remoteName == "audio.m4a", audio.artifacts[0].byteCount == audio.totalBytes,
              let checksum = audio.artifacts[0].checksum, checksum.count == 64,
              checksum.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
        struct Input: Encodable { let id: UUID; let request: CloudMacWorkRequest; let audio: CloudAudioDescriptor }
        guard let data = try? JSONEncoder.prometheusCloudEncoder.encode(Input(id: recordingID, request: request, audio: audio)) else { return nil }
        var bytes = Array(SHA256.hash(data: data).prefix(16))
        bytes[6] = (bytes[6] & 0x0f) | 0x80; bytes[8] = (bytes[8] & 0x3f) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }
}

nonisolated struct CloudMacWorkLease: Codable, Equatable, Sendable {
    var schemaVersion = 1
    let recordingID: UUID
    let workKey: UUID
    let owner: UUID
    let token: UUID
    var expiresAt: Date
    var completedResult: String?
}
