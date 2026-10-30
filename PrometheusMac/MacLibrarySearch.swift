import Foundation
import Observation

nonisolated struct MacSearchMatch: Equatable, Sendable {
    let field: String
    let snippet: String
    let version: MacReadingSource?
    let transcriptID: UUID?
    let timestamp: TimeInterval?
}

nonisolated struct MacSearchNavigation: Identifiable, Equatable {
    let id = UUID()
    let recordingID: UUID
    let match: MacSearchMatch
}

/// A navegação aguarda validação; lista vazia durante o carregamento não
/// significa que a ocorrência deixou de existir.
nonisolated enum MacSearchReadingResolution {
    case waiting
    case available(MacReadingVersion)
    case unavailable

    static func resolve(_ match: MacSearchMatch, versions: [MacReadingVersion], ready: Bool) -> Self {
        guard match.version != nil else { return .unavailable }
        guard ready else { return .waiting }
        guard let version = versions.first(where: { $0.id == match.version && $0.transcript.id == match.transcriptID }) else {
            return .unavailable
        }
        return .available(version)
    }
}

nonisolated struct MacSearchDocument: Sendable {
    let audio: CloudAudioDescriptor
    let transcript: CloudTranscript
    let analysis: CloudMeetingAnalysis?
}

nonisolated enum MacSearchPolicy {
    static func match(_ query: String, envelope: CloudRecordingEnvelope,
                      local: MacSearchDocument?, refinement: CloudMacRefinement?) -> MacSearchMatch? {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return nil }
        func hit(_ text: String, field: String, version: MacReadingSource? = nil,
                 transcriptID: UUID? = nil, timestamp: TimeInterval? = nil) -> MacSearchMatch? {
            guard let range = text.range(of: term, options: [.caseInsensitive, .diacriticInsensitive]) else { return nil }
            let start = text.index(range.lowerBound, offsetBy: -50, limitedBy: text.startIndex) ?? text.startIndex
            let end = text.index(range.upperBound, offsetBy: 110, limitedBy: text.endIndex) ?? text.endIndex
            return .init(field: field, snippet: String(text[start..<end]).replacingOccurrences(of: "\n", with: " "),
                version: version, transcriptID: transcriptID, timestamp: timestamp)
        }
        if let found = hit(envelope.title, field: "Título") ?? hit(envelope.notes, field: "Notas") { return found }
        for speaker in envelope.speakers ?? [] {
            if let found = hit(speaker.displayName, field: "Falante") ?? hit(speaker.localLabel, field: "Falante") { return found }
        }
        var texts: [(MacReadingSource, CloudTranscript, CloudMeetingAnalysis?)] = []
        if let original = envelope.transcript {
            texts.append((.original, original, envelope.analysisForCurrentTranscript))
            if let refinement, refinement.isValid(for: envelope.id, transcript: original, duration: envelope.duration) {
                texts.append((.refined, original, refinement.analysis))
            }
        }
        if let local, local.audio == envelope.audio {
            texts.append((.local, local.transcript, local.analysis.flatMap {
                $0.isValid(for: local.transcript, duration: envelope.duration) ? $0 : nil
            }))
        }
        for (source, text, analysis) in texts {
            let name = source == .local ? "Mac" : source == .refined ? "Refinado" : "Original"
            if let analysis {
                if let found = hit(analysis.summary, field: "Resumo · \(name)", version: source, transcriptID: text.id) { return found }
                for item in analysis.items {
                    if let found = hit(item.text, field: "Item · \(name)", version: source, transcriptID: text.id,
                                       timestamp: item.sourceTimestamp) { return found }
                }
            }
            for segment in text.segments {
                if let found = hit(segment.text, field: "Transcrição · \(name)", version: source, transcriptID: text.id,
                    timestamp: segment.startTime.isFinite && segment.startTime >= 0 && segment.startTime <= envelope.duration ? segment.startTime : nil) { return found }
            }
            if let found = hit(text.text, field: "Transcrição · \(name)", version: source, transcriptID: text.id) { return found }
        }
        return nil
    }
}

/// Índice efêmero, sem Spotlight/CloudKit. Lê checkpoints concluídos sem
/// disparar IA, baixar áudio ou guardar perfis acústicos no índice.
@MainActor @Observable final class MacLibrarySearchIndex {
    private let store: MacTranscriptionStore
    private var revision = UUID()
    private(set) var documents: [UUID: MacSearchDocument] = [:]
    private(set) var isLoading = false
    private(set) var unreadableIDs = Set<UUID>()
    init(store: MacTranscriptionStore = MacTranscriptionStore()) { self.store = store }

    func rebuild(envelopes: [CloudRecordingEnvelope], recent: [UUID: MacTranscriptionCheckpoint],
                 mayContinue: () -> Bool = { true }) async {
        let ticket = UUID()
        revision = ticket
        isLoading = true
        defer { if revision == ticket { isLoading = false } }
        var next: [UUID: MacSearchDocument] = [:]
        var errors = Set<UUID>()
        for envelope in envelopes {
            guard !Task.isCancelled, revision == ticket, mayContinue() else { return }
            do {
                let checkpoint: MacTranscriptionCheckpoint?
                if let memory = recent[envelope.id], memory.matches(envelope) { checkpoint = memory }
                else { checkpoint = try await store.load(for: envelope) }
                guard let checkpoint, checkpoint.matches(envelope), checkpoint.isComplete else { continue }
                next[envelope.id] = .init(audio: envelope.audio, transcript: checkpoint.transcript, analysis: checkpoint.analysis)
            } catch { errors.insert(envelope.id) }
        }
        guard !Task.isCancelled, revision == ticket, mayContinue() else { return }
        documents = next
        unreadableIDs = errors
    }
}
