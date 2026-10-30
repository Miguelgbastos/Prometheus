import Foundation

nonisolated enum MacReadingSource: String, Codable, Sendable { case original, local, refined }

nonisolated struct MacReadingSelection: Codable, Sendable, Equatable {
    let source: MacReadingSource
    let transcriptID: UUID
    let analysisID: UUID?
    let audio: CloudAudioDescriptor
}

nonisolated struct MacReadingVersion: Identifiable, Sendable {
    let selection: MacReadingSelection
    let title: String
    let transcript: CloudTranscript
    let analysis: CloudMeetingAnalysis?
    var id: MacReadingSource { selection.source }
}

nonisolated enum MacReadingPolicy {
    /// O prazo de fallback limita o primeiro processamento, não a preferência
    /// de leitura. A chegada posterior do Mac continua sendo a principal.
    static func prefersMac(_ envelope: CloudRecordingEnvelope) -> Bool {
        envelope.macWorkRequest?.schemaVersion == 1
    }
    static func versions(envelope: CloudRecordingEnvelope, checkpoint: MacTranscriptionCheckpoint?,
                         refinement: CloudMacRefinement?,
                         shouldCancel: @Sendable () -> Bool = { false }) -> [MacReadingVersion] {
        guard !shouldCancel() else { return [] }
        var values: [MacReadingVersion] = []
        if let original = envelope.transcript {
            let analysis = envelope.analysisForCurrentTranscript
            values.append(.init(selection: .init(source: .original, transcriptID: original.id,
                analysisID: analysis?.id, audio: envelope.audio), title: "Versão original sincronizada", transcript: original, analysis: analysis))
            if let refinement, refinement.isValid(for: envelope.id, transcript: original, duration: envelope.duration) {
                values.append(.init(selection: .init(source: .refined, transcriptID: original.id,
                    analysisID: refinement.analysis.id, audio: envelope.audio), title: "Resumo refinado no Mac", transcript: original, analysis: refinement.analysis))
            }
        }
        guard !shouldCancel() else { return [] }
        if let checkpoint, checkpoint.isComplete, checkpoint.matches(envelope),
           checkpoint.sourceTranscriptID == envelope.transcript?.id {
            let text = checkpoint.transcript
            let analysis = checkpoint.analysis.flatMap { $0.isValid(for: text, duration: envelope.duration) ? $0 : nil }
            values.append(.init(selection: .init(source: .local, transcriptID: text.id,
                analysisID: analysis?.id, audio: envelope.audio), title: "Transcrição e análise do Mac", transcript: text, analysis: analysis))
        }
        return shouldCancel() ? [] : values
    }

    static func resolve(_ selection: MacReadingSelection?, versions: [MacReadingVersion],
                        preferMac: Bool = false) -> MacReadingVersion? {
        if preferMac {
            return versions.first(where: { $0.id == .local })
                ?? versions.first(where: { $0.id == .refined })
                ?? versions.first(where: { $0.id == .original })
        }
        if let selection, let exact = versions.first(where: { $0.selection == selection }) { return exact }
        return versions.first(where: { $0.id == .original }) ?? versions.first
    }
}

nonisolated struct MacMeetingMetadata: Codable, Sendable, Equatable {
    let title: String
    let notes: String
    var isValid: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && title.count <= 512 && notes.count <= 100_000
    }
}

nonisolated struct CachedMacRefinement: Codable, Sendable, Equatable {
    let refinement: CloudMacRefinement
    var needsUpload: Bool
}

nonisolated struct MacLibrarySnapshot: Codable, Sendable, Equatable {
    static let currentVersion = 1
    var schemaVersion = currentVersion
    var envelopes: [CloudRecordingEnvelope] = []
    var refinements: [CachedMacRefinement] = []
    var lastSuccessfulRefresh: Date?
    // Opcional para ler os caches v1 existentes sem migração destrutiva.
    var localMetadata: [String: MacMeetingMetadata]? = nil
    var readingSelections: [String: MacReadingSelection]? = nil
    var metadataStates: [String: MeetingMetadataState]? = nil
}

nonisolated enum MacLibraryCacheError: LocalizedError {
    case unsupportedVersion
    case transcriptChanged
    case recoveredUnreadableCache
    case invalidRefinement
    case invalidMetadata

    var errorDescription: String? {
        switch self {
        case .unsupportedVersion: "Esta biblioteca local foi salva por uma versão mais recente do Prometheus."
        case .transcriptChanged: "A transcrição mudou durante a geração. Gere o resultado novamente com a versão atual."
        case .recoveredUnreadableCache: "A cópia local inválida foi preservada para recuperação. A biblioteca será restaurada pelo iCloud."
        case .invalidRefinement: "O resultado não possui evidências válidas para esta transcrição. Gere o resumo novamente."
        case .invalidMetadata: "Informe um título com até 512 caracteres e notas com até 100 mil caracteres."
        }
    }
}

/// Metadados e resultados permanecem no sandbox do Mac. A gravação atômica
/// protege a versão anterior se o processo for interrompido durante um save.
/// Áudio continua separado, na pasta de cópias explicitamente baixadas.
actor MacLibraryCache {
    private let rootOverride: URL?
    private var snapshot: MacLibrarySnapshot?

    init(root: URL? = nil) { rootOverride = root }

    func load() throws -> MacLibrarySnapshot {
        if let snapshot { return snapshot }
        let url = try fileURL()
        guard FileManager.default.fileExists(atPath: url.path) else {
            let empty = MacLibrarySnapshot()
            snapshot = empty
            return empty
        }
        // Falha de leitura (por exemplo, disco inacessível) não é tratada como
        // corrupção e nunca provoca movimentação do arquivo.
        let data = try Data(contentsOf: url)
        let loaded: MacLibrarySnapshot
        do {
            loaded = try JSONDecoder.prometheusCloudDecoder.decode(MacLibrarySnapshot.self, from: data)
        } catch {
            let preserved = url.deletingLastPathComponent()
                .appendingPathComponent("library-unreadable-\(UUID().uuidString).json")
            try FileManager.default.moveItem(at: url, to: preserved)
            snapshot = MacLibrarySnapshot()
            throw MacLibraryCacheError.recoveredUnreadableCache
        }
        guard loaded.schemaVersion == MacLibrarySnapshot.currentVersion else {
            throw MacLibraryCacheError.unsupportedVersion
        }
        snapshot = loaded
        return loaded
    }

    func replace(envelopes: [CloudRecordingEnvelope], refreshedAt: Date) throws {
        var next = try load()
        let live = try envelopes.filter { try !RecordingDeletionJournal.markerExists($0.id) }
        let latest = Dictionary(live.map { ($0.recordingID, $0) }, uniquingKeysWith: { _, last in last })
        let sorted = latest.values.sorted { $0.createdAt > $1.createdAt }
        if sorted == next.envelopes, let previous = next.lastSuccessfulRefresh,
           refreshedAt.timeIntervalSince(previous) < 300 { return }
        next.envelopes = sorted
        next.refinements.removeAll {
            latest[$0.refinement.recordingID]?.transcript?.id != $0.refinement.sourceTranscriptID
        }
        next.lastSuccessfulRefresh = refreshedAt
        try commit(next)
    }

    func save(refinement: CloudMacRefinement, needsUpload: Bool) throws {
        guard try !RecordingDeletionJournal.markerExists(refinement.recordingID) else { throw RecordingDeletionError.deleted }
        var next = try load()
        guard let envelope = next.envelopes.first(where: { $0.recordingID == refinement.recordingID }),
              let transcript = envelope.transcript, transcript.id == refinement.sourceTranscriptID else {
            throw MacLibraryCacheError.transcriptChanged
        }
        guard refinement.isValid(for: envelope.recordingID, transcript: transcript, duration: envelope.duration) else {
            throw MacLibraryCacheError.invalidRefinement
        }
        next.refinements.removeAll { $0.refinement.recordingID == refinement.recordingID }
        next.refinements.append(CachedMacRefinement(refinement: refinement, needsUpload: needsUpload))
        try commit(next)
    }

    func remove(recordingIDs: Set<UUID>) throws {
        guard !recordingIDs.isEmpty else { return }
        var next = try load()
        let previous = next
        next.envelopes.removeAll { recordingIDs.contains($0.recordingID) }
        next.refinements.removeAll { recordingIDs.contains($0.refinement.recordingID) }
        for id in recordingIDs { next.localMetadata?.removeValue(forKey: id.uuidString) }
        for id in recordingIDs { next.readingSelections?.removeValue(forKey: id.uuidString) }
        for id in recordingIDs { next.metadataStates?.removeValue(forKey: id.uuidString) }
        if next != previous { try commit(next) }
    }

    func saveReadingSelection(_ value: MacReadingSelection?, recordingID: UUID) throws {
        guard try !RecordingDeletionJournal.markerExists(recordingID) else { throw RecordingDeletionError.deleted }
        var next = try load()
        var choices = next.readingSelections ?? [:]
        choices[recordingID.uuidString] = value
        next.readingSelections = choices
        try commit(next)
    }

    func saveMetadata(_ metadata: MacMeetingMetadata, recordingID: UUID) throws {
        guard metadata.isValid else { throw MacLibraryCacheError.invalidMetadata }
        guard try !RecordingDeletionJournal.markerExists(recordingID) else { throw RecordingDeletionError.deleted }
        var next = try load()
        var values = next.localMetadata ?? [:]
        values[recordingID.uuidString] = metadata
        next.localMetadata = values
        try commit(next)
    }

    /// O editor pode ficar aberto durante uma recepção remota. Campos não
    /// editados acompanham o valor mais novo; o mesmo campo exige reabertura.
    func saveEditedMetadata(_ metadata: MacMeetingMetadata, recordingID: UUID,
                            baseline: MacMeetingMetadata) throws -> MacMeetingMetadata {
        guard metadata.isValid else { throw MacLibraryCacheError.invalidMetadata }
        guard try !RecordingDeletionJournal.markerExists(recordingID) else { throw RecordingDeletionError.deleted }
        var next = try load()
        var values = next.localMetadata ?? [:]
        let latest = values[recordingID.uuidString] ?? baseline
        func merge(_ edited: String, _ base: String, _ current: String) throws -> String {
            if edited == base { return current }
            guard current == base || current == edited else { throw MeetingMetadataError.conflict }
            return edited
        }
        let result = try MacMeetingMetadata(title: merge(metadata.title, baseline.title, latest.title),
            notes: merge(metadata.notes, baseline.notes, latest.notes))
        values[recordingID.uuidString] = result
        next.localMetadata = values
        try commit(next)
        return result
    }

    func saveSyncedMetadata(_ metadata: MacMeetingMetadata, state: MeetingMetadataState, recordingID: UUID,
                            expectedLocal: MacMeetingMetadata, expectedState: MeetingMetadataState?) throws -> MacMeetingMetadata {
        guard metadata.isValid, state.isValid else { throw MacLibraryCacheError.invalidMetadata }
        guard try !RecordingDeletionJournal.markerExists(recordingID) else { throw RecordingDeletionError.deleted }
        var next = try load()
        guard next.metadataStates?[recordingID.uuidString] == expectedState else { throw MeetingMetadataError.conflict }
        var values = next.localMetadata ?? [:]
        var states = next.metadataStates ?? [:]
        let latest = values[recordingID.uuidString]
        let merged = MacMeetingMetadata(title: latest.map { $0.title != expectedLocal.title ? $0.title : metadata.title } ?? metadata.title,
            notes: latest.map { $0.notes != expectedLocal.notes ? $0.notes : metadata.notes } ?? metadata.notes)
        values[recordingID.uuidString] = merged; states[recordingID.uuidString] = state
        next.localMetadata = values; next.metadataStates = states
        try commit(next)
        return merged
    }

    /// Uma resposta atrasada não confirma como enviado um resultado mais novo.
    func markUploaded(recordingID: UUID, refinementID: UUID) throws {
        var next = try load()
        guard let index = next.refinements.firstIndex(where: {
            $0.refinement.recordingID == recordingID && $0.refinement.id == refinementID
        }) else { return }
        next.refinements[index].needsUpload = false
        try commit(next)
    }

    private func fileURL() throws -> URL {
        let root = try rootOverride ?? FileManager.default.url(for: .applicationSupportDirectory,
            in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("Prometheus/Library", isDirectory: true)
        return root.appendingPathComponent("library-v1.json")
    }

    private func commit(_ next: MacLibrarySnapshot) throws {
        let url = try fileURL()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder.prometheusCloudEncoder.encode(next).write(to: url, options: .atomic)
        snapshot = next
    }
}
