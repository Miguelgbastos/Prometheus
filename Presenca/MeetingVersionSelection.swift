import Foundation
import SwiftData

/// Evita decodificar o payload de uma reunião longa a cada controle da tela.
/// Cache efêmero e limitado; alteração do Data invalida a entrada do mesmo ID.
@MainActor enum MeetingMacPayloadCache {
    private final class Entry: NSObject {
        let data: Data
        let version: CloudMacTranscription
        init(data: Data, version: CloudMacTranscription) { self.data = data; self.version = version }
    }
    private static let cache: NSCache<NSString, Entry> = {
        let value = NSCache<NSString, Entry>()
        value.countLimit = 8
        value.totalCostLimit = 16 * 1_024 * 1_024
        return value
    }()
    static func decode(_ data: Data, id: UUID) -> CloudMacTranscription? {
        guard data.count <= CloudMacTranscription.maximumPayloadBytes else { return nil }
        let key = id.uuidString as NSString
        if let saved = cache.object(forKey: key), saved.data == data { return saved.version }
        guard let version = try? JSONDecoder.prometheusCloudDecoder.decode(CloudMacTranscription.self, from: data),
              version.isValid(for: version.recordingID, audio: version.sourceAudio, transcriptID: version.sourceTranscriptID) else { return nil }
        cache.setObject(Entry(data: data, version: version), forKey: key, cost: data.count)
        return version
    }
}

nonisolated struct MeetingVersionChoice: Codable, Equatable, Sendable {
    var schemaVersion = 1
    let id: UUID
    let recordingID: UUID
    let resultID: UUID
    let sourceTranscriptID: UUID?
    let audioIdentity: AudioIdentity

    /// Apenas metadados locais. Nem paths de sandbox nem perfis acústicos.
    struct AudioIdentity: Codable, Equatable, Sendable {
        let captureSessionID: UUID?
        let assetID: UUID?
        let duration: TimeInterval
        let format: String?
        let byteCount: Int64?
        let checksum: String?
        @MainActor init(_ recording: Recording) {
            captureSessionID = recording.captureSessionID
            assetID = recording.audioAsset?.id
            duration = recording.duration
            format = recording.audioAsset?.format
            byteCount = recording.audioAsset?.fileSize
            checksum = recording.audioAsset?.checksum
        }
    }
}

nonisolated struct MeetingReadingVersion: Sendable {
    let transcript: CloudTranscript?
    let speakers: [CloudSpeaker]
    let analysis: CloudMeetingAnalysis?
    let macVersion: CloudMacTranscription?
    let needsReview: Bool
    var isMac: Bool { macVersion != nil }
    var originTitle: String { isMac ? "Mac" : "iPhone" }
    var organizerSources: [AppleOrganizerSuggestionSource] {
        (analysis?.items ?? []).compactMap {
            guard let kind = AnalysisItemKind(rawValue: $0.kind) else { return nil }
            return .init(id: $0.id, kind: kind, text: $0.text, dueDate: $0.dueDate, organizer: $0.organizer,
                sourceTimestamp: $0.sourceTimestamp, assignee: $0.assignee)
        }
    }

    func searchSnapshot(title: String, notes: String) -> MeetingSearchSnapshot {
        MeetingSearchSnapshot(title: title, notes: notes, summaries: analysis.map { [$0.summary] } ?? [],
            transcriptExcerpts: (transcript?.segments.map {
                .init(text: $0.text, startTime: $0.startTime)
            } ?? []) + (transcript.map { [.init(text: $0.text)] } ?? []))
    }
}

nonisolated struct MeetingVersionTarget: Equatable, Sendable {
    let recordingID: UUID
    let resultID: UUID
    let revisionID: UUID
    let audioIdentity: MeetingVersionChoice.AudioIdentity
}

nonisolated enum MeetingVersionSelectionError: LocalizedError {
    case changed, busy
    var errorDescription: String? {
        switch self {
        case .changed: "A versão ou a origem da reunião mudou. Revise a transcrição antes de escolher novamente."
        case .busy: "Aguarde o processamento desta reunião terminar antes de trocar a versão principal."
        }
    }
}

/// Selecionar não reexecuta IA, não copia áudio, não cria Speaker/Transcript
/// e não altera o envelope oficial. Os leitores usam uma fotografia portátil.
@MainActor enum MeetingVersionSelection {
    static func prefersMac(_ recording: Recording) -> Bool {
        recording.processingJobs.contains { $0.type == .initial && $0.shouldPreferMac }
            || recording.macOriginEnvelope?.macWorkRequest?.schemaVersion == 1
    }
    static func target(resultID: UUID, in recording: Recording) -> MeetingVersionTarget? {
        guard let version = macVersion(resultID: resultID, in: recording) else { return nil }
        return .init(recordingID: recording.id, resultID: resultID, revisionID: version.revisionID,
            audioIdentity: .init(recording))
    }
    static func choice(in recording: Recording) -> MeetingVersionChoice? {
        guard let data = recording.preferredTranscriptChoiceData,
              let value = try? JSONDecoder().decode(MeetingVersionChoice.self, from: data),
              value.schemaVersion == 1, value.recordingID == recording.id else { return nil }
        return value
    }

    static func macVersion(resultID: UUID, in recording: Recording) -> CloudMacTranscription? {
        let source = recording.transcripts.max(by: { $0.createdAt < $1.createdAt })
        let sourceID = recording.cloudSourceEnvelopeData == nil ? source?.id : recording.macOriginEnvelope?.transcript?.id
        guard recording.cloudSourceEnvelopeData == nil || recording.macOriginEnvelope != nil else { return nil }
        guard let result = recording.processingJobs.flatMap(\.results).first(where: { $0.id == resultID }),
              let version = result.macTranscription, version.id == result.id,
              result.sourceTranscriptID == sourceID,
              version.sourceAudio.duration == recording.duration,
              version.recordingID == recording.id, version.sourceTranscriptID == sourceID,
              TranscriptionQualityPolicy.isUsable(text: version.transcript.text,
                segmentCount: version.transcript.segments.count, audioDuration: recording.duration) else { return nil }
        if let asset = recording.audioAsset {
            guard asset.format == version.sourceAudio.format else { return nil }
            if asset.fileSize > 0, asset.format == "m4a", asset.fileSize != version.sourceAudio.totalBytes { return nil }
            if let checksum = asset.checksum, let remote = version.sourceAudio.checksum, checksum != remote { return nil }
        }
        return version
    }

    static func resolve(_ recording: Recording) -> MeetingReadingVersion {
        // Política derivada: não altera escolha salva, originais ou histórico.
        // Resultados inválidos para o áudio/origem atual nunca assumem a leitura.
        if prefersMac(recording), let version = recording.processingJobs.flatMap(\.results)
            .compactMap({ macVersion(resultID: $0.id, in: recording) })
            .sorted(by: {
                $0.createdAt == $1.createdAt ? $0.id.uuidString > $1.id.uuidString : $0.createdAt > $1.createdAt
            }).first {
            return .init(transcript: version.transcript, speakers: version.speakers ?? [],
                analysis: version.analysis, macVersion: version, needsReview: false)
        }
        // Em Preferir Mac, uma escolha antiga não esconde o fallback atual.
        if !prefersMac(recording),
           let selected = choice(in: recording),
           selected.audioIdentity == MeetingVersionChoice.AudioIdentity(recording),
           let version = macVersion(resultID: selected.resultID, in: recording),
           selected.sourceTranscriptID == version.sourceTranscriptID {
            return .init(transcript: version.transcript, speakers: version.speakers ?? [],
                analysis: version.analysis, macVersion: version, needsReview: false)
        }
        let transcript = recording.transcripts.max(by: { $0.createdAt < $1.createdAt }).map { CloudTranscript($0) }
        let candidate = transcript.flatMap { source in
            recording.analyses.filter { $0.sourceTranscriptID == source.id }
                .max(by: { $0.createdAt < $1.createdAt }).map { CloudMeetingAnalysis($0) }
        }
        let analysis = transcript.flatMap { source in
            candidate.flatMap {
                $0.isValid(for: source, duration: recording.duration)
                    && TranscriptionQualityPolicy.isUsable(text: source.text, segmentCount: source.segments.count,
                        audioDuration: recording.duration) ? $0 : nil
            }
        }
        return .init(transcript: transcript, speakers: recording.speakers.map {
            .init(id: $0.id, displayName: $0.displayName, localLabel: $0.localLabel, manuallyAdjusted: $0.manuallyAdjusted)
        }, analysis: analysis, macVersion: nil,
            needsReview: !prefersMac(recording) && recording.preferredTranscriptChoiceData != nil)
    }

    static func choose(_ target: MeetingVersionTarget, recording: Recording, in context: ModelContext) throws {
        try requireEditable(recording, in: context)
        guard target.recordingID == recording.id,
              target.audioIdentity == MeetingVersionChoice.AudioIdentity(recording),
              let version = macVersion(resultID: target.resultID, in: recording),
              version.revisionID == target.revisionID else { throw MeetingVersionSelectionError.changed }
        if let current = self.choice(in: recording), current.resultID == target.resultID,
           current.sourceTranscriptID == version.sourceTranscriptID, current.audioIdentity == target.audioIdentity { return }
        let choice = MeetingVersionChoice(id: UUID(), recordingID: recording.id, resultID: target.resultID,
            sourceTranscriptID: version.sourceTranscriptID, audioIdentity: .init(recording))
        let previous = recording.preferredTranscriptChoiceData
        recording.preferredTranscriptChoiceData = try JSONEncoder().encode(choice)
        do { try context.save() }
        catch { recording.preferredTranscriptChoiceData = previous; throw error }
    }

    static func restorePhone(expectedChoiceID: UUID?, recording: Recording, in context: ModelContext) throws {
        try requireEditable(recording, in: context)
        guard choice(in: recording)?.id == expectedChoiceID else { throw MeetingVersionSelectionError.changed }
        let previous = recording.preferredTranscriptChoiceData
        recording.preferredTranscriptChoiceData = nil
        do { try context.save() }
        catch { recording.preferredTranscriptChoiceData = previous; throw error }
    }

    private static func requireEditable(_ recording: Recording, in context: ModelContext) throws {
        guard recording.modelContext === context, recording.state == .completed,
              try !RecordingDeletionJournal.markerExists(recording.id) else { throw MeetingVersionSelectionError.changed }
        guard !recording.processingJobs.contains(where: { $0.state == .processing }) else {
            throw MeetingVersionSelectionError.busy
        }
    }
}
