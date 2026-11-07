import Foundation

/// Contrato versionado de uma reunião completa para o iCloud privado.
///
/// O banco SwiftData continua sendo o índice local. Este envelope é a fonte
/// portátil usada entre iPhone e Mac: inclui os dados da reunião, mas nunca
/// inclui paths do sandbox. Os arquivos de áudio são descritos separadamente
/// e serão enviados como assets imutáveis do CloudKit.
nonisolated struct CloudRecordingEnvelope: Codable, Sendable, Equatable {
    static let currentSchemaVersion = 3

    let schemaVersion: Int
    let recordingID: UUID
    let title: String
    let createdAt: Date
    let startedAt: Date?
    let endedAt: Date?
    let duration: TimeInterval
    let state: String
    let notes: String
    let languageIdentifier: String?
    let captureSessionID: UUID?
    let audio: CloudAudioDescriptor
    /// Dados derivados. O áudio original continua separado em assets imutáveis.
    /// Todos são opcionais para que registros da versão 1 continuem legíveis.
    let transcript: CloudTranscript?
    let speakers: [CloudSpeaker]?
    let analysis: CloudMeetingAnalysis?
    /// Ausente nos envelopes antigos: sem esse vínculo não é seguro exibir
    /// um resumo como evidência da transcrição atual.
    var analysisSourceTranscriptID: UUID? = nil
    var originDevice: String? = nil
    var macWorkRequest: CloudMacWorkRequest? = nil
    var timeZoneIdentifier: String? = nil
    var restoredTransferData: Data? = nil

    @MainActor init(recording: Recording, audio: CloudAudioDescriptor) {
        schemaVersion = Self.currentSchemaVersion
        recordingID = recording.id
        title = recording.title
        createdAt = recording.createdAt
        startedAt = recording.startedAt
        endedAt = recording.endedAt
        duration = recording.duration
        state = recording.stateRaw
        notes = recording.notes
        languageIdentifier = recording.detectedLanguageIdentifier
        captureSessionID = recording.captureSessionID
        self.audio = audio
        timeZoneIdentifier = recording.captureTimeZoneIdentifier

        if recording.cloudSourceEnvelopeData == nil,
           let job = recording.processingJobs.filter({ $0.type == .initial && $0.shouldPreferMac })
                .min(by: { $0.createdAt < $1.createdAt }),
           let fallback = job.fallbackAfter {
            macWorkRequest = .init(id: job.id, requestedAt: job.createdAt, fallbackAt: fallback,
                profile: job.profileRaw, schedule: UserDefaults.standard.string(forKey: "processingSchedule") ?? "automatic")
            let language = UserDefaults.standard.string(forKey: "transcriptionLocale") ?? "pt-BR"
            macWorkRequest?.languageIdentifier = language == "automatic" ? nil : language
        }

        let latestTranscript = recording.transcripts.max(by: { $0.createdAt < $1.createdAt })
        transcript = latestTranscript.map { CloudTranscript($0) }
        speakers = recording.speakers
            .sorted { $0.localLabel.localizedStandardCompare($1.localLabel) == .orderedAscending }
            .map {
                CloudSpeaker(
                    id: $0.id,
                    displayName: $0.displayName,
                    localLabel: $0.localLabel,
                    manuallyAdjusted: $0.manuallyAdjusted
                )
            }

        let latestAnalysis = latestTranscript.flatMap { transcript in
            recording.analyses.filter { $0.sourceTranscriptID == transcript.id }
                .max(by: { $0.createdAt < $1.createdAt })
        }
        let candidate = latestAnalysis.map { CloudMeetingAnalysis($0) }
        if let candidate, let transcript, candidate.isValid(for: transcript, duration: duration) {
            analysis = candidate
            analysisSourceTranscriptID = transcript.id
        } else {
            analysis = nil
        }
    }
}

nonisolated struct CloudTranscript: Codable, Sendable, Equatable {
    let id: UUID
    let languageIdentifier: String
    let engine: String
    let engineVersion: String
    let text: String
    let segments: [CloudTranscriptSegment]
}

extension CloudTranscript {
    @MainActor init(_ transcript: Transcript) {
        self.init(id: transcript.id, languageIdentifier: transcript.languageIdentifier,
            engine: transcript.engine, engineVersion: transcript.engineVersion, text: transcript.text,
            segments: transcript.segments.sorted { $0.startTime < $1.startTime }.map {
                .init(id: $0.id, startTime: $0.startTime, endTime: $0.endTime,
                    text: $0.text, speakerID: $0.speakerID, confidence: $0.confidence)
            })
    }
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

    /// O modelo produz sugestões; a publicação exige evidência da versão
    /// exata, inclusive para payloads recuperados do cache/iCloud.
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

extension CloudMeetingAnalysis {
    @MainActor init(_ analysis: MeetingAnalysis) {
        self.init(id: analysis.id, summary: analysis.summary, items: analysis.items.map {
            .init(id: $0.id, kind: $0.kindRaw, text: $0.text, sourceTimestamp: $0.sourceTimestamp,
                assignee: $0.assignee, dueDate: $0.dueDate, organizer: $0.organizerMetadata)
        }, configuration: analysis.configurationData.flatMap { try? JSONDecoder().decode(MeetingAnalysisConfiguration.self, from: $0) })
    }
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

/// Metadados verificáveis de cada objeto de áudio que acompanha a reunião.
/// `remoteName` é estável e independente da localização no aparelho.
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

/// Arquivo local já fechado que pode ser enviado como `CKAsset`. A URL não é
/// persistida nem enviada ao CloudKit; ela existe apenas durante a transferência.
nonisolated struct CloudAudioUploadItem: Sendable, Equatable, Identifiable {
    let artifact: CloudAudioArtifact
    let localURL: URL

    var id: String { artifact.id }
}

nonisolated struct CloudRecordingTransferPlan: Sendable, Equatable {
    let envelope: CloudRecordingEnvelope
    let uploads: [CloudAudioUploadItem]
}

nonisolated enum CloudRecordingTransferError: LocalizedError, Equatable {
    case originalAudioMissing
    case manifestMissing
    case malformedManifest
    case nonFinalSegment(sequence: Int)
    case segmentMissing(fileName: String)

    var errorDescription: String? {
        switch self {
        case .originalAudioMissing:
            "O áudio original não está disponível neste aparelho."
        case .manifestMissing:
            "O manifesto dos segmentos de áudio não está disponível."
        case .malformedManifest:
            "O manifesto dos segmentos de áudio não é válido."
        case let .nonFinalSegment(sequence):
            "O segmento \(sequence) ainda não foi finalizado."
        case let .segmentMissing(fileName):
            "O segmento \(fileName) não está disponível neste aparelho."
        }
    }
}

/// Constrói uma transferência integral somente depois que a captura foi
/// encerrada. Não reencoda, não move e não altera o áudio original.
nonisolated enum CloudRecordingTransferPlanner {
    @MainActor static func plan(for recording: Recording) throws -> CloudRecordingTransferPlan {
        let sourceURL = recording.originalAudioURL
        let format = recording.audioAsset?.format ?? "m4a"

        let uploads: [CloudAudioUploadItem]
        switch format {
        case "caf-segments":
            uploads = try segmentedUploads(in: sourceURL)
        default:
            guard FileManager.default.fileExists(atPath: sourceURL.path) else {
                throw CloudRecordingTransferError.originalAudioMissing
            }
            uploads = [uploadItem(named: "audio.m4a", url: sourceURL)]
        }

        let descriptor = CloudAudioDescriptor(
            format: format,
            totalBytes: uploads.reduce(0) { $0 + $1.artifact.byteCount },
            duration: recording.duration,
            checksum: recording.audioAsset?.checksum,
            artifacts: uploads.map(\.artifact)
        )
        return CloudRecordingTransferPlan(
            envelope: CloudRecordingEnvelope(recording: recording, audio: descriptor),
            uploads: uploads
        )
    }

    private static func segmentedUploads(in directory: URL) throws -> [CloudAudioUploadItem] {
        let manifestURL = directory.appendingPathComponent("manifest.json")
        guard FileManager.default.fileExists(atPath: manifestURL.path) else {
            throw CloudRecordingTransferError.manifestMissing
        }
        guard let manifest = try? AtomicManifestWriter.read(from: manifestURL) else {
            throw CloudRecordingTransferError.malformedManifest
        }

        var uploads = [uploadItem(named: "manifest.json", url: manifestURL)]
        for segment in manifest.finalizedSegments.sorted(by: { $0.sequence < $1.sequence }) {
            guard segment.state == .finalized || segment.state == .recovered else {
                throw CloudRecordingTransferError.nonFinalSegment(sequence: segment.sequence)
            }
            let url = directory.appendingPathComponent(segment.fileName)
            guard FileManager.default.fileExists(atPath: url.path) else {
                throw CloudRecordingTransferError.segmentMissing(fileName: segment.fileName)
            }
            uploads.append(uploadItem(named: "segments/\(segment.fileName)", url: url))
        }
        return uploads
    }

    private static func uploadItem(named name: String, url: URL) -> CloudAudioUploadItem {
        let size = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        return CloudAudioUploadItem(
            artifact: CloudAudioArtifact(
                remoteName: name,
                checksum: RecordingFileManager.checksum(of: url),
                byteCount: size
            ),
            localURL: url
        )
    }
}
