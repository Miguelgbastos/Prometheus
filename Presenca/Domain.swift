import Foundation
import SwiftData

enum ProcessingProfile: String, CaseIterable, Codable, Identifiable, Sendable {
    case efficient
    case balanced
    case quality

    var id: String { rawValue }

    var title: String {
        switch self {
        case .efficient: "Eficiente"
        case .balanced: "Equilibrado"
        case .quality: "Qualidade"
        }
    }

    var detail: String {
        switch self {
        case .efficient: "Menor consumo; falantes podem ser identificados depois"
        case .balanced: "Transcrição e identificação local de falantes"
        case .quality: "Prioriza análise detalhada e identificação de falantes"
        }
    }
}

/// Escolhas que realmente afetam o pipeline local. O perfil do job é salvo
/// junto com a reunião, portanto mudanças em Ajustes valem para novas
/// gravações e não descartam checkpoints de um processamento já iniciado.
nonisolated enum ProcessingProfilePolicy {
    static func runsAutomaticDiarization(for profile: ProcessingProfile) -> Bool {
        switch profile {
        case .efficient: false
        case .balanced, .quality: true
        }
    }
}

enum ProcessingPreference: String, CaseIterable, Codable, Identifiable {
    case iPhoneFirst
    case preferMac

    var id: String { rawValue }
    var title: String { self == .iPhoneFirst ? "Processar no iPhone" : "Preferir Mac" }
}

enum ProcessingSchedule: String, CaseIterable, Codable, Identifiable {
    case automatic
    case whenCharging
    case wifiAndCharging
    case manual

    var id: String { rawValue }

    var title: String {
        switch self {
        case .automatic: "Automaticamente"
        case .whenCharging: "Quando estiver carregando"
        case .wifiAndCharging: "Wi‑Fi e carregando"
        case .manual: "Manualmente"
        }
    }
}

enum ProcessingJobType: String, Codable {
    case initial, refinement, reprocess
}

enum RecordingState: String, Codable {
    case ready, recording, paused, interrupted, completed, failed
}

enum JobState: String, Codable {
    case queued, waitingForManual, waitingForResources, waitingForMac, processing, completed, failed
}

enum ResultKind: String, Codable {
    case initial, refined
}

@Model
final class Recording {
    @Attribute(.unique) var id: UUID
    var title: String
    var createdAt: Date
    /// Opcional para permitir migração segura dos primeiros bancos do MVP.
    var startedAt: Date?
    var endedAt: Date?
    var duration: TimeInterval
    /// Caminho de um arquivo M4A criado uma única vez; a aplicação nunca o sobrescreve.
    var originalAudioPath: String
    var stateRaw: String
    var notes: String
    var detectedLanguageIdentifier: String?
    var activeResultID: UUID?
    /// Escolha local de leitura/exportação, independente da origem oficial
    /// enviada ao Mac e de activeResultID. Opcional para migrar bancos antigos.
    var preferredTranscriptChoiceData: Data?
    /// Envelope de origem do Mac. Nunca é republicado como captura do iPhone.
    /// Opcional para migração; não contém paths nem perfis acústicos.
    var cloudSourceEnvelopeData: Data?
    /// Baseline e conflitos de título/notas, salvos atomicamente com os campos.
    var cloudMetadataStateData: Data?
    var createdByDeviceID: UUID?
    var expectedSpeakerCount: Int?
    /// Última alteração de nomes recebida do companion Mac. Evita que o mesmo
    /// registro remoto sobrescreva uma edição local posterior ao reabrir o app.
    var lastCloudSpeakerEditID: UUID?
    /// Identifica a sessão física que originou o áudio. O valor é opcional
    /// para migrar com segurança as gravações já existentes, mas torna o
    /// salvamento de um rascunho recuperado idempotente nas novas capturas.
    var captureSessionID: UUID?
    var captureTimeZoneIdentifier: String?
    @Relationship(deleteRule: .cascade, inverse: \AudioAsset.recording) var audioAsset: AudioAsset?
    @Relationship(deleteRule: .cascade, inverse: \ProcessingJob.recording) var processingJobs: [ProcessingJob]
    @Relationship(deleteRule: .cascade, inverse: \Transcript.recording) var transcripts: [Transcript]
    @Relationship(deleteRule: .cascade, inverse: \Speaker.recording) var speakers: [Speaker]
    @Relationship(deleteRule: .cascade, inverse: \MeetingAnalysis.recording) var analyses: [MeetingAnalysis]

    init(
        title: String,
        createdAt: Date = .now,
        duration: TimeInterval,
        originalAudioPath: String,
        state: RecordingState = .completed,
        createdByDeviceID: UUID? = nil,
        captureSessionID: UUID? = nil
    ) {
        self.id = UUID()
        self.title = title
        self.createdAt = createdAt
        self.startedAt = createdAt
        self.endedAt = createdAt.addingTimeInterval(duration)
        self.duration = duration
        self.originalAudioPath = originalAudioPath
        self.stateRaw = state.rawValue
        self.notes = ""
        self.detectedLanguageIdentifier = nil
        self.activeResultID = nil
        self.preferredTranscriptChoiceData = nil
        self.cloudSourceEnvelopeData = nil
        self.createdByDeviceID = createdByDeviceID
        self.expectedSpeakerCount = nil
        self.lastCloudSpeakerEditID = nil
        self.captureSessionID = captureSessionID
        self.captureTimeZoneIdentifier = TimeZone.current.identifier
        self.audioAsset = nil
        self.processingJobs = []
        self.transcripts = []
        self.speakers = []
        self.analyses = []
    }

    var state: RecordingState { RecordingState(rawValue: stateRaw) ?? .ready }
    var originalAudioURL: URL { RecordingFileManager.resolvedURL(for: originalAudioPath) }
    var hasOriginalAudio: Bool { FileManager.default.fileExists(atPath: originalAudioURL.path) }
}

/// Metadados do arquivo capturado. O caminho aponta sempre para o mesmo M4A;
/// processadores devem produzir novos artefatos e nunca alterar este arquivo.
@Model
final class AudioAsset {
    @Attribute(.unique) var id: UUID
    var relativeFilePath: String
    var format: String
    var fileSize: Int64
    var duration: TimeInterval
    var checksum: String?
    var cloudStatusRaw: String
    var createdAt: Date
    var recording: Recording?

    init(relativeFilePath: String, format: String = "m4a", fileSize: Int64 = 0, duration: TimeInterval, checksum: String? = nil) {
        self.id = UUID()
        self.relativeFilePath = relativeFilePath
        self.format = format
        self.fileSize = fileSize
        self.duration = duration
        self.checksum = checksum
        self.cloudStatusRaw = "localOnly"
        self.createdAt = .now
    }
}

@Model
final class Transcript {
    @Attribute(.unique) var id: UUID
    var languageIdentifier: String
    var createdAt: Date
    var engine: String
    var engineVersion: String
    var text: String
    var recording: Recording?
    @Relationship(deleteRule: .cascade, inverse: \TranscriptSegment.transcript) var segments: [TranscriptSegment]

    init(languageIdentifier: String, engine: String, engineVersion: String, text: String = "") {
        self.id = UUID()
        self.languageIdentifier = languageIdentifier
        self.createdAt = .now
        self.engine = engine
        self.engineVersion = engineVersion
        self.text = text
        self.segments = []
    }
}

@Model
final class TranscriptSegment {
    @Attribute(.unique) var id: UUID
    var startTime: TimeInterval
    var endTime: TimeInterval
    var text: String
    var speakerID: UUID?
    var confidence: Double?
    var transcript: Transcript?

    init(startTime: TimeInterval, endTime: TimeInterval, text: String, speakerID: UUID? = nil, confidence: Double? = nil) {
        self.id = UUID()
        self.startTime = startTime
        self.endTime = endTime
        self.text = text
        self.speakerID = speakerID
        self.confidence = confidence
    }
}

@Model
final class Speaker {
    @Attribute(.unique) var id: UUID
    var displayName: String
    var localLabel: String
    /// Marca correções feitas pelo usuário na atribuição de trechos. Isso é
    /// distinto do nome: o usuário pode corrigir uma mistura e preferir não
    /// nomear o grupo naquele momento.
    var manuallyAdjusted: Bool = false
    var recording: Recording?

    init(
        id: UUID = UUID(),
        displayName: String = "",
        localLabel: String,
        manuallyAdjusted: Bool = false
    ) {
        self.id = id
        self.displayName = displayName
        self.localLabel = localLabel
        self.manuallyAdjusted = manuallyAdjusted
    }
}

@Model
final class MeetingAnalysis {
    @Attribute(.unique) var id: UUID
    var summary: String
    var configurationData: Data?
    var createdAt: Date
    /// Liga o resumo à versão exata da transcrição usada como evidência.
    /// Registros anteriores a esta migração ficam sem vínculo e não são
    /// apresentados como resultado confiável.
    var sourceTranscriptID: UUID?
    var recording: Recording?
    @Relationship(deleteRule: .cascade, inverse: \AnalysisItem.analysis) var items: [AnalysisItem]

    init(summary: String = "", sourceTranscriptID: UUID? = nil) {
        self.id = UUID()
        self.summary = summary
        self.createdAt = .now
        self.sourceTranscriptID = sourceTranscriptID
        self.items = []
    }
}

@Model
final class AnalysisItem {
    @Attribute(.unique) var id: UUID
    var kindRaw: String
    var text: String
    var sourceTimestamp: TimeInterval?
    var assignee: String?
    var dueDate: Date?
    var organizerData: Data?
    var analysis: MeetingAnalysis?

    init(kind: AnalysisItemKind, text: String, sourceTimestamp: TimeInterval? = nil, assignee: String? = nil, dueDate: Date? = nil) {
        self.id = UUID()
        self.kindRaw = kind.rawValue
        self.text = text
        self.sourceTimestamp = sourceTimestamp
        self.assignee = assignee
        self.dueDate = dueDate
    }

    var kind: AnalysisItemKind { AnalysisItemKind(rawValue: kindRaw) ?? .keyPoint }
    var organizerMetadata: MeetingOrganizerMetadata? {
        guard let organizerData else { return nil }
        guard organizerData.count <= 32_768,
              let value = try? JSONDecoder.prometheusCloudDecoder.decode(MeetingOrganizerMetadata.self, from: organizerData),
              value.isValid else {
            return .init(intent: .none, quote: "", dateText: nil, startTimeText: nil, endTimeText: nil, location: nil, context: nil)
        }
        return value
    }
}

@Model
final class ProcessingJob {
    @Attribute(.unique) var id: UUID
    var createdAt: Date
    var typeRaw: String?
    var profileRaw: String
    var stateRaw: String
    var shouldPreferMac: Bool
    var fallbackAfter: Date?
    var preferredDeviceClass: String?
    var claimedByDeviceID: UUID?
    var claimVersion: Int?
    var claimExpiresAt: Date?
    var pipelineVersion: String?
    var deferralReasonRaw: String?
    var startedAt: Date?
    /// Última evidência de progresso do pipeline. Opcional para migrar jobs
    /// iniciados antes do watchdog sensível a atividade.
    var lastActivityAt: Date?
    var completedAt: Date?
    /// Checkpoint Codable dos trechos concluídos. É opcional para migrar sem
    /// invalidar jobs criados por versões anteriores do app.
    var transcriptionCheckpointData: Data?
    var lastErrorMessage: String?
    var lastErrorRetryable: Bool?
    var automaticResumeAttempts: Int?
    var diarizationCheckpointData: Data?
    var recording: Recording?
    @Relationship(deleteRule: .cascade, inverse: \ProcessingResult.job) var results: [ProcessingResult]

    init(recording: Recording, profile: ProcessingProfile, shouldPreferMac: Bool, type: ProcessingJobType = .initial) {
        self.id = UUID()
        self.createdAt = .now
        self.typeRaw = type.rawValue
        self.profileRaw = profile.rawValue
        self.stateRaw = shouldPreferMac ? JobState.waitingForMac.rawValue : JobState.queued.rawValue
        self.shouldPreferMac = shouldPreferMac
        self.fallbackAfter = shouldPreferMac ? Calendar.current.date(byAdding: .minute, value: 30, to: .now) : nil
        self.preferredDeviceClass = shouldPreferMac ? "mac" : "iPhone"
        self.claimedByDeviceID = nil
        self.claimVersion = 0
        self.claimExpiresAt = nil
        self.pipelineVersion = "1"
        self.deferralReasonRaw = nil
        self.startedAt = nil
        self.lastActivityAt = nil
        self.completedAt = nil
        self.transcriptionCheckpointData = nil
        self.lastErrorMessage = nil
        self.lastErrorRetryable = nil
        self.automaticResumeAttempts = 0
        self.diarizationCheckpointData = nil
        self.recording = recording
        self.results = []
    }

    var profile: ProcessingProfile { ProcessingProfile(rawValue: profileRaw) ?? .balanced }
    var state: JobState { JobState(rawValue: stateRaw) ?? .queued }
    var type: ProcessingJobType { ProcessingJobType(rawValue: typeRaw ?? "") ?? .initial }
    var deferralReason: ProcessingDeferralReason? { deferralReasonRaw.flatMap(ProcessingDeferralReason.init(rawValue:)) }
}

@Model
final class ProcessingResult {
    @Attribute(.unique) var id: UUID
    var createdAt: Date
    var kindRaw: String
    var transcript: String
    var summary: String
    var profileRaw: String?
    var processingDeviceID: UUID?
    var pipelineVersion: String?
    var transcriptionEngineVersion: String?
    var diarizationEngineVersion: String?
    var intelligenceEngineVersion: String?
    /// Resultado inicial/refinado só é válido para a transcrição que o gerou.
    var sourceTranscriptID: UUID?
    var job: ProcessingJob?
    /// Versão alternativa recebida do Mac. Não participa da seleção da
    /// transcrição oficial nem altera os grupos de falantes do iPhone.
    @Attribute(.externalStorage) var macTranscriptionData: Data?

    init(kind: ResultKind, transcript: String = "", summary: String = "", profile: ProcessingProfile = .balanced) {
        self.id = UUID()
        self.createdAt = .now
        self.kindRaw = kind.rawValue
        self.transcript = transcript
        self.summary = summary
        self.profileRaw = profile.rawValue
        self.processingDeviceID = nil
        self.pipelineVersion = "1"
        self.transcriptionEngineVersion = nil
        self.diarizationEngineVersion = nil
        self.intelligenceEngineVersion = nil
        self.sourceTranscriptID = nil
        self.macTranscriptionData = nil
    }

    @MainActor var macTranscription: CloudMacTranscription? {
        guard let macTranscriptionData else { return nil }
        return MeetingMacPayloadCache.decode(macTranscriptionData, id: id)
    }

    var kind: ResultKind { ResultKind(rawValue: kindRaw) ?? .initial }
    var profile: ProcessingProfile { ProcessingProfile(rawValue: profileRaw ?? "") ?? .balanced }
}

struct RecordingDraft: Equatable {
    /// Diretório de uma sessão segmentada, ou arquivo único de uma instalação
    /// antiga. Durante a migração ambos são recuperáveis.
    let url: URL
    let duration: TimeInterval
    let createdAt: Date
    let timeline: AudioTimeline?
    /// O mesmo identificador acompanha a recuperação para que um único áudio
    /// nunca gere duas reuniões se a interface for reconstruída pelo sistema.
    let sessionID: UUID
    let timeZoneIdentifier: String?

    init(
        url: URL,
        duration: TimeInterval,
        createdAt: Date,
        timeline: AudioTimeline? = nil,
        sessionID: UUID = UUID(),
        timeZoneIdentifier: String? = nil
    ) {
        self.url = url
        self.duration = duration
        self.createdAt = createdAt
        self.timeline = timeline
        self.sessionID = sessionID
        self.timeZoneIdentifier = timeZoneIdentifier
    }

    var isSegmentedCapture: Bool { timeline != nil }
}

enum RecordingPolicy {
    nonisolated static let macFallbackDelay: TimeInterval = 30 * 60

    nonisolated static func fallbackDate(from date: Date = .now) -> Date {
        date.addingTimeInterval(macFallbackDelay)
    }
}
