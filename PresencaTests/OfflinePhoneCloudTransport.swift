import Foundation
@testable import Prometheus

/// Os testes locais não devem construir CKContainer, mesmo que não cheguem
/// a chamar uma operação remota. O host sem assinatura não tem entitlements.
/// Fluxos que exercitam sincronização injetam seus próprios bancos simulados.
struct OfflinePhoneCloudTransport: PhoneCloudRecordingTransport {
    func upload(_ plan: CloudRecordingTransferPlan) async throws { throw URLError(.notConnectedToInternet) }
    func uploadMetadata(_ envelope: CloudRecordingEnvelope) async throws { throw URLError(.notConnectedToInternet) }
    func macRefinement(for id: UUID) async throws -> CloudMacRefinement? { throw URLError(.notConnectedToInternet) }
    func macSpeakerEdits(for id: UUID) async throws -> CloudMacSpeakerEdits? { throw URLError(.notConnectedToInternet) }
    func macTranscription(for id: UUID) async throws -> CloudMacTranscription? { throw URLError(.notConnectedToInternet) }
    func isDeleted(_ id: UUID) async throws -> Bool { throw URLError(.notConnectedToInternet) }
    func delete(_ entry: RecordingDeletionEntry) async throws { throw URLError(.notConnectedToInternet) }
}
