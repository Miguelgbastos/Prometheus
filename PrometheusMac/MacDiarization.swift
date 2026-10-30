import Foundation
import Observation
import CryptoKit

/// Checkpoints das etapas são independentes: um modelo indisponível não apaga
/// texto/resumo já concluído, e uma revisão humana nunca é reinferida.
actor MacAutomaticEnrichmentEngine: MacAutomaticEnriching {
    private let analyzer: any MacMeetingAnalyzing
    private let speakerIdentifier: any MacSpeakerIdentifying
    init(analyzer: any MacMeetingAnalyzing = MacRefinementEngine(),
         speakerIdentifier: any MacSpeakerIdentifying = MacFluidSpeakerIdentifier()) {
        self.analyzer = analyzer; self.speakerIdentifier = speakerIdentifier
    }
    func enrich(envelope: CloudRecordingEnvelope, url: URL, store: MacTranscriptionStore,
                profile: MacRefinementProfile) async throws -> CloudMacTranscription {
        try await enrich(envelope: envelope, url: url, store: store, profile: profile, progress: { _ in })
    }
    func enrich(envelope: CloudRecordingEnvelope, url: URL, store: MacTranscriptionStore,
                profile: MacRefinementProfile,
                progress: @escaping @Sendable (MacAutomaticStep) async -> Void) async throws -> CloudMacTranscription {
        guard var checkpoint = try await store.load(for: envelope), checkpoint.isComplete,
              checkpoint.sourceTranscriptID == envelope.transcript?.id else { throw MacTranscriptionError.invalidCheckpoint }
        try Task.checkCancellation()
        var summaryError: (any Error)?
        if checkpoint.analysis?.isValid(for: checkpoint.transcript, duration: checkpoint.duration) != true {
            await progress(.summary)
            do {
                let analysis: CloudMeetingAnalysis
                if let existing = checkpoint.analysis,
                   !MeetingSummaryQualityPolicy.isUsable(existing.summary),
                   existing.hasValidItems(for: checkpoint.transcript, duration: checkpoint.duration) {
                    analysis = try await analyzer.repairSummary(existing, transcript: checkpoint.transcript, profile: profile)
                } else {
                    analysis = try await analyzer.refine(transcript: checkpoint.transcript, profile: profile, context: envelope.analysisContext)
                }
                try Task.checkCancellation()
                guard analysis.isValid(for: checkpoint.transcript, duration: checkpoint.duration) else {
                    throw MacRefinementError.invalidOutput
                }
                checkpoint = try await store.update(for: envelope, transcriptID: checkpoint.transcriptID) { $0.analysis = analysis }
            } catch is CancellationError { throw CancellationError() }
            catch {
                // Foundation Models indisponível não impede agrupar as vozes.
                summaryError = error
            }
        }
        try Task.checkCancellation()
        if checkpoint.diarizationComplete != true {
            await progress(.speakers)
            checkpoint = try await MacDiarizationEngine(store: store, provider: speakerIdentifier)
                .identify(envelope: envelope, url: url) { _, _ in }
        }
        try Task.checkCancellation()
        if let summaryError { throw summaryError }
        return try MacSpeakerPublication.make(from: checkpoint)
    }
}

/// Publica uma fotografia da revisão, sem copiar checkpoint, perfis ou histórico.
nonisolated enum MacSpeakerPublication {
    private struct Identity: Encodable {
        let recordingID: UUID
        let sourceTranscriptID: UUID?
        let sourceAudio: CloudAudioDescriptor
        let transcript: CloudTranscript
        let speakers: [CloudSpeaker]
    }

    static func make(from checkpoint: MacTranscriptionCheckpoint) throws -> CloudMacTranscription {
        guard checkpoint.isComplete, checkpoint.diarizationComplete == true,
              MacDiarizationPresentation.state(in: checkpoint) != nil else { throw MacTranscriptionError.invalidCheckpoint }
        let review = try MacSpeakerReview.load(from: checkpoint)
        let display = MacDiarizationPresentation.transcript(in: checkpoint)
        let speakers = MacDiarizationPresentation.speakerIDs(in: checkpoint).map { id in
            CloudSpeaker(id: id, displayName: checkpoint.speakerNames?[id] ?? "",
                localLabel: MacDiarizationPresentation.name(for: id, in: checkpoint),
                manuallyAdjusted: checkpoint.speakerNames?[id] != nil || review.redirects.values.contains(id)
                    || (review.assignments ?? []).contains { $0.speakerID == id })
        }.sorted { $0.id.uuidString < $1.id.uuidString }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let identity = Identity(recordingID: checkpoint.recordingID, sourceTranscriptID: checkpoint.sourceTranscriptID,
            sourceAudio: checkpoint.sourceAudio, transcript: display, speakers: speakers)
        let id = CloudMacTranscription.contentID(try encoder.encode(identity))
        let transcript = CloudTranscript(id: id, languageIdentifier: display.languageIdentifier, engine: display.engine,
            engineVersion: display.engineVersion, text: display.text, segments: display.segments)
        let version = CloudMacTranscription(schemaVersion: 3, recordingID: checkpoint.recordingID,
            sourceTranscriptID: checkpoint.sourceTranscriptID, sourceAudio: checkpoint.sourceAudio,
            createdAt: .now, transcript: transcript, analysis: checkpoint.analysis, speakers: speakers)
        guard version.hasOriginalContent(checkpoint.transcript), version.isValid(for: checkpoint.recordingID,
            audio: checkpoint.sourceAudio, transcriptID: checkpoint.sourceTranscriptID) else {
            throw MacTranscriptionError.invalidCheckpoint
        }
        return version
    }
}

nonisolated enum MacSpeakerEdit: Sendable {
    case merge(UUID, UUID)
    case assign([UUID], UUID?)
    case separate([UUID])
    case automatic([UUID])
    case undo
}

/// Correções humanas são uma camada reversível; nunca reescrevem a inferência.
nonisolated struct MacSpeakerReview: Codable, Sendable, Equatable {
    struct Assignment: Codable, Sendable, Equatable {
        let segmentID: UUID
        let speakerID: UUID?
    }
    var schemaVersion: Int
    let transcriptID: UUID
    let diarizationDigest: Data
    var redirects: [UUID: UUID]
    // Opcionais para ler revisões de mesclagem gravadas antes desta entrega.
    var assignments: [Assignment]? = nil
    var createdSpeakerIDs: [UUID]? = nil

    init(checkpoint: MacTranscriptionCheckpoint) throws {
        guard checkpoint.diarizationComplete == true, let data = checkpoint.diarizationData else {
            throw MacTranscriptionError.invalidCheckpoint
        }
        schemaVersion = 2
        transcriptID = checkpoint.transcriptID
        diarizationDigest = Data(SHA256.hash(data: data))
        redirects = [:]
    }

    static func load(from checkpoint: MacTranscriptionCheckpoint) throws -> Self {
        guard let data = checkpoint.speakerReviewData else { return try Self(checkpoint: checkpoint) }
        var value = try JSONDecoder.prometheusCloudDecoder.decode(Self.self, from: data)
        try value.validate(checkpoint)
        value.schemaVersion = 2
        return value
    }

    func validate(_ checkpoint: MacTranscriptionCheckpoint) throws {
        let automatic = Set(MacDiarizationPresentation.automaticSpeakerIDs(in: checkpoint))
        let created = createdSpeakerIDs ?? []
        let known = automatic.union(created)
        let segmentIDs = Set(checkpoint.transcript.segments.map(\.id))
        let overrides = assignments ?? []
        guard (schemaVersion == 2 || (schemaVersion == 1 && assignments == nil && createdSpeakerIDs == nil)),
              checkpoint.diarizationComplete == true,
              transcriptID == checkpoint.transcriptID, let data = checkpoint.diarizationData,
              diarizationDigest == Data(SHA256.hash(data: data)), redirects.count <= known.count,
              created.count <= 1_024, Set(created).count == created.count,
              automatic.isDisjoint(with: created),
              overrides.count <= segmentIDs.count, Set(overrides.map(\.segmentID)).count == overrides.count,
              overrides.allSatisfy({ assignment in
                  segmentIDs.contains(assignment.segmentID) && (assignment.speakerID.map {
                      known.contains($0) && redirects[$0] == nil
                  } ?? true)
              }),
              redirects.allSatisfy({ source, target in
                  source != target && known.contains(source) && known.contains(target) && redirects[target] == nil
              }) else { throw MacTranscriptionError.invalidCheckpoint }
    }

    mutating func merge(_ source: UUID, into target: UUID, checkpoint: MacTranscriptionCheckpoint) throws {
        try validate(checkpoint)
        let known = Set(MacDiarizationPresentation.automaticSpeakerIDs(in: checkpoint) + (createdSpeakerIDs ?? []))
        guard source != target, known.contains(source), known.contains(target),
              redirects[source] == nil, redirects[target] == nil else { throw MacTranscriptionError.invalidCheckpoint }
        // Achata cadeias: se A já foi mesclado em B e B vai para C, A também vai para C.
        for key in Array(redirects.keys) where redirects[key] == source { redirects[key] = target }
        redirects[source] = target
        assignments = assignments?.map {
            Assignment(segmentID: $0.segmentID, speakerID: $0.speakerID == source ? target : $0.speakerID)
        }
        try validate(checkpoint)
    }

    mutating func apply(_ edit: MacSpeakerEdit, checkpoint: MacTranscriptionCheckpoint) throws {
        try validate(checkpoint)
        switch edit {
        case let .merge(source, target): try merge(source, into: target, checkpoint: checkpoint)
        case let .assign(ids, target): try assign(ids, to: target, checkpoint: checkpoint)
        case let .separate(ids):
            // Valida antes de criar uma identidade, para não deixar grupos vazios em caso de erro.
            try validateSelection(ids, checkpoint: checkpoint)
            let newID = UUID()
            createdSpeakerIDs = (createdSpeakerIDs ?? []) + [newID]
            try assign(ids, to: newID, checkpoint: checkpoint)
        case let .automatic(ids):
            try validateSelection(ids, checkpoint: checkpoint)
            let selection = Set(ids)
            let remaining = (assignments ?? []).filter { !selection.contains($0.segmentID) }
            assignments = remaining.isEmpty ? nil : remaining
        case .undo: throw MacTranscriptionError.invalidCheckpoint
        }
        try validate(checkpoint)
    }

    private func validateSelection(_ ids: [UUID], checkpoint: MacTranscriptionCheckpoint) throws {
        let known = Set(checkpoint.transcript.segments.map(\.id))
        guard !ids.isEmpty, Set(ids).count == ids.count, Set(ids).isSubset(of: known) else {
            throw MacTranscriptionError.invalidCheckpoint
        }
    }

    private mutating func assign(_ ids: [UUID], to target: UUID?, checkpoint: MacTranscriptionCheckpoint) throws {
        try validateSelection(ids, checkpoint: checkpoint)
        if let target {
            let known = Set(MacDiarizationPresentation.automaticSpeakerIDs(in: checkpoint) + (createdSpeakerIDs ?? []))
            guard known.contains(target), redirects[target] == nil else { throw MacTranscriptionError.invalidCheckpoint }
        }
        let selection = Set(ids)
        assignments = (assignments ?? []).filter { !selection.contains($0.segmentID) }
            + ids.map { Assignment(segmentID: $0, speakerID: target) }
    }

    func speaker(for automatic: UUID) -> UUID { redirects[automatic] ?? automatic }
}

nonisolated protocol MacSpeakerIdentifying: Sendable {
    func identify(audio: AudioAssetDescriptor, checkpoint: DiarizationCheckpoint?,
        progress: @escaping @Sendable (Double, String) async -> Void,
        save: @escaping @Sendable (DiarizationCheckpoint) async throws -> Void) async throws
}

actor MacFluidSpeakerIdentifier: MacSpeakerIdentifying {
    func identify(audio: AudioAssetDescriptor, checkpoint: DiarizationCheckpoint?,
        progress: @escaping @Sendable (Double, String) async -> Void,
        save: @escaping @Sendable (DiarizationCheckpoint) async throws -> Void) async throws {
        _ = try await FluidAudioDiarizationProvider().diarize(audio: audio, expectedSpeakerCount: nil,
            progress: progress, checkpoint: checkpoint, windowCompleted: save)
    }
}

nonisolated enum MacDiarizationPresentation {
    static func state(in checkpoint: MacTranscriptionCheckpoint) -> DiarizationCheckpoint? {
        guard let data = checkpoint.diarizationData,
              let state = try? JSONDecoder.prometheusCloudDecoder.decode(DiarizationCheckpoint.self, from: data),
              state.isReadable(audioDuration: checkpoint.duration, expectedSpeakerCount: nil) else { return nil }
        return state
    }

    static func automaticSpeakerIDs(in checkpoint: MacTranscriptionCheckpoint) -> [UUID] {
        let turns = state(in: checkpoint)?.windows.flatMap(\.segments).sorted { $0.startTime < $1.startTime } ?? []
        var seen = Set<UUID>()
        return turns.map(\.speakerID).filter { seen.insert($0).inserted }
    }

    static func speakerIDs(in checkpoint: MacTranscriptionCheckpoint) -> [UUID] {
        let review = try? MacSpeakerReview.load(from: checkpoint)
        let used = Set((review?.assignments ?? []).compactMap(\.speakerID) + Array((review?.redirects ?? [:]).values))
        let created = (review?.createdSpeakerIDs ?? []).filter { used.contains($0) }
        return (automaticSpeakerIDs(in: checkpoint) + created)
            .filter { review?.redirects[$0] == nil }
    }

    /// Uma frase que cruza várias vozes NÃO é atribuída à voz majoritária.
    /// Mantém o texto sem autor até haver evidência temporal suficiente.
    static func transcript(in checkpoint: MacTranscriptionCheckpoint) -> CloudTranscript {
        guard checkpoint.diarizationComplete == true, let state = state(in: checkpoint) else { return checkpoint.transcript }
        let review = try? MacSpeakerReview.load(from: checkpoint)
        let turns = state.windows.flatMap(\.segments).map { turn in
            DiarizationSegmentDraft(speakerID: review?.speaker(for: turn.speakerID) ?? turn.speakerID,
                startTime: turn.startTime, endTime: turn.endTime, confidence: turn.confidence)
        }
        let overrides = Dictionary(uniqueKeysWithValues: (review?.assignments ?? []).map { ($0.segmentID, $0) })
        let original = checkpoint.transcript
        let automatic = SpeakerTurnAligner.assign(transcriptSegments: original.segments.map {
            TranscriptSegmentDraft(startTime: $0.startTime, endTime: $0.endTime, text: $0.text, speakerID: nil, confidence: $0.confidence)
        }, diarizationSegments: turns)
        let segments = zip(original.segments, automatic).map { word, assignment in
            let speaker: UUID?
            if let override = overrides[word.id] { speaker = override.speakerID }
            else { speaker = assignment.speakerID }
            return CloudTranscriptSegment(id: word.id, startTime: word.startTime, endTime: word.endTime,
                text: word.text, speakerID: speaker, confidence: word.confidence)
        }
        return CloudTranscript(id: original.id, languageIdentifier: original.languageIdentifier,
            engine: original.engine, engineVersion: original.engineVersion, text: original.text, segments: segments)
    }


    static func name(for speaker: UUID, in checkpoint: MacTranscriptionCheckpoint) -> String {
        let name = checkpoint.speakerNames?[speaker]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !name.isEmpty { return name }
        let allIDs = automaticSpeakerIDs(in: checkpoint) + ((try? MacSpeakerReview.load(from: checkpoint))?.createdSpeakerIDs ?? [])
        return "Voz \((allIDs.firstIndex(of: speaker) ?? 0) + 1)"
    }
}

actor MacDiarizationEngine {
    private let store: MacTranscriptionStore
    private let provider: any MacSpeakerIdentifying
    init(store: MacTranscriptionStore, provider: any MacSpeakerIdentifying = MacFluidSpeakerIdentifier()) {
        self.store = store
        self.provider = provider
    }

    func identify(envelope: CloudRecordingEnvelope, url: URL,
        progress: @escaping @Sendable (Double, String) async -> Void) async throws -> MacTranscriptionCheckpoint {
        guard let checkpoint = try await store.load(for: envelope), checkpoint.isComplete,
              FileManager.default.fileExists(atPath: url.path) else { throw MacTranscriptionError.invalidCheckpoint }
        let state = try checkpoint.diarizationData.map {
            try JSONDecoder.prometheusCloudDecoder.decode(DiarizationCheckpoint.self, from: $0)
        }
        if checkpoint.diarizationComplete == true {
            guard let state, state.windows.count == DiarizationWindowingPolicy.chunks(for: checkpoint.duration).count,
                  !state.windows.flatMap(\.segments).isEmpty else { throw MacTranscriptionError.invalidCheckpoint }
            try Self.validate(state, duration: checkpoint.duration, allowCompletedLegacy: true)
            return checkpoint
        }
        let store = self.store
        let transcriptID = checkpoint.transcriptID
        try await provider.identify(audio: .init(url: url, duration: checkpoint.duration, format: envelope.audio.format),
            checkpoint: state, progress: progress) { state in
                try Self.validate(state, duration: checkpoint.duration)
                let data = try JSONEncoder.prometheusCloudEncoder.encode(state)
                _ = try await store.update(for: envelope, transcriptID: transcriptID) {
                    $0.diarizationData = data
                    $0.diarizationComplete = false
                }
            }
        try Task.checkCancellation()
        guard let saved = try await store.load(for: envelope),
              let state = MacDiarizationPresentation.state(in: saved),
              state.windows.count == DiarizationWindowingPolicy.chunks(for: checkpoint.duration).count,
              !state.windows.flatMap(\.segments).isEmpty else { throw OnDeviceDiarizationError.noSpeech }
        return try await store.update(for: envelope, transcriptID: transcriptID) { $0.diarizationComplete = true }
    }

    nonisolated private static func validate(_ state: DiarizationCheckpoint, duration: Double, allowCompletedLegacy: Bool = false) throws {
        let windows = DiarizationWindowingPolicy.chunks(for: duration)
        let compatible = allowCompletedLegacy ? state.isReadable(audioDuration: duration, expectedSpeakerCount: nil)
            : state.isCompatible(audioDuration: duration, expectedSpeakerCount: nil)
        guard compatible,
              state.windows.count <= windows.count, state.speakerProfiles.count <= 1_024,
              state.speakerProfiles.keys.allSatisfy({ UUID(uuidString: $0) != nil }),
              state.speakerProfiles.values.allSatisfy({ $0.count <= 2_048 && $0.allSatisfy(\.isFinite) }),
              (state.speakerProfileWeights ?? [:]).allSatisfy({ key, weight in
                  state.speakerProfiles[key] != nil && weight.isFinite && weight >= 0 && weight <= duration + 0.01
              }),
              Set(state.windows.map(\.index)).count == state.windows.count,
              state.windows.allSatisfy({ window in
                  windows.indices.contains(window.index) && window.segments.allSatisfy {
                      $0.startTime.isFinite && $0.endTime.isFinite && $0.startTime >= windows[window.index].contentStart
                          && $0.endTime > $0.startTime && $0.endTime <= windows[window.index].end + 0.01
                  }
              }) else { throw MacTranscriptionError.invalidCheckpoint }
    }
}

@MainActor @Observable final class MacDiarizationCoordinator {
    private(set) var activeRecordingID: UUID?
    private(set) var progress = 0.0
    private(set) var message = ""
    private(set) var errors: [UUID: String] = [:]
    private var task: Task<Void, Never>?
    private var activeAttempt: UUID?
    private struct PresentationKey: Equatable {
        let diarization: Data
        let review: Data?
    }
    private var presentationKeys: [UUID: PresentationKey] = [:]
    private(set) var displayTranscripts: [UUID: CloudTranscript] = [:]

    func displayTranscript(for checkpoint: MacTranscriptionCheckpoint) -> CloudTranscript? {
        guard checkpoint.diarizationComplete == true, let data = checkpoint.diarizationData,
              presentationKeys[checkpoint.recordingID] == PresentationKey(diarization: data, review: checkpoint.speakerReviewData),
              displayTranscripts[checkpoint.recordingID]?.id == checkpoint.transcriptID else { return nil }
        return displayTranscripts[checkpoint.recordingID]
    }

    func refreshPresentation(_ envelope: CloudRecordingEnvelope, transcription: MacTranscriptionCoordinator) async {
        guard let checkpoint = transcription.checkpoints[envelope.id], checkpoint.diarizationComplete == true,
              let data = checkpoint.diarizationData else { return }
        let key = PresentationKey(diarization: data, review: checkpoint.speakerReviewData)
        guard presentationKeys[envelope.id] != key || displayTranscripts[envelope.id]?.id != checkpoint.transcriptID else { return }
        let display = await Task.detached(priority: .utility) {
            MacDiarizationPresentation.transcript(in: checkpoint)
        }.value
        guard transcription.checkpoints[envelope.id]?.transcriptID == checkpoint.transcriptID,
              transcription.checkpoints[envelope.id]?.diarizationData == data,
              transcription.checkpoints[envelope.id]?.speakerReviewData == checkpoint.speakerReviewData else { return }
        presentationKeys[envelope.id] = key
        displayTranscripts[envelope.id] = display
    }

    func start(_ envelope: CloudRecordingEnvelope, url: URL, transcription: MacTranscriptionCoordinator, reprocess: Bool = false) {
        guard activeRecordingID == nil, transcription.beginSpeakerIdentification(for: envelope.id) else { return }
        activeRecordingID = envelope.id
        progress = 0
        message = "Preparando modelos locais de identificação de vozes"
        errors[envelope.id] = nil
        let attempt = UUID()
        activeAttempt = attempt
        task = Task { [self] in
            defer {
                activeRecordingID = nil
                activeAttempt = nil
                task = nil
            }
            do {
                if reprocess { try await transcription.checkpointStore.restartSpeakerIdentification(for: envelope) }
                _ = try await MacDiarizationEngine(store: transcription.checkpointStore)
                    .identify(envelope: envelope, url: url) { [weak self] fraction, message in
                        await self?.update(fraction, message: message, attempt: attempt)
                    }
            } catch is CancellationError {
                errors[envelope.id] = "Identificação pausada. As janelas concluídas foram preservadas."
            } catch {
                errors[envelope.id] = "A identificação não terminou. O áudio, o texto e o progresso foram preservados. " + error.localizedDescription
            }
            transcription.endSpeakerIdentification(for: envelope.id)
            await transcription.load(envelope)
            await refreshPresentation(envelope, transcription: transcription)
        }
    }
    func cancel() { task?.cancel() }

    func forgetDeletedRecordings(_ ids: Set<UUID>) {
        if let activeRecordingID, ids.contains(activeRecordingID) { cancel() }
        for id in ids {
            displayTranscripts.removeValue(forKey: id)
            presentationKeys.removeValue(forKey: id)
            errors.removeValue(forKey: id)
        }
    }

    /// Comparação otimista impede que uma confirmação aberta use um estado antigo.
    func review(_ expected: MacTranscriptionCheckpoint, envelope: CloudRecordingEnvelope,
                transcription: MacTranscriptionCoordinator, source: UUID? = nil, target: UUID? = nil,
                undo: Bool = false) async {
        if undo { await edit(.undo, expected: expected, envelope: envelope, transcription: transcription) }
        else if let source, let target {
            await edit(.merge(source, target), expected: expected, envelope: envelope, transcription: transcription)
        }
    }

    func edit(_ edit: MacSpeakerEdit, expected: MacTranscriptionCheckpoint, envelope: CloudRecordingEnvelope,
              transcription: MacTranscriptionCoordinator) async {
        guard transcription.beginSpeakerIdentification(for: envelope.id) else { return }
        do {
            _ = try await transcription.checkpointStore.update(for: envelope, transcriptID: expected.transcriptID) { current in
                guard current.diarizationData == expected.diarizationData,
                      current.chunks == expected.chunks,
                      current.speakerReviewData == expected.speakerReviewData,
                      current.speakerReviewUndo == expected.speakerReviewUndo else { throw MacTranscriptionError.invalidCheckpoint }
                var history = current.speakerReviewUndo ?? []
                if case .undo = edit {
                    guard let previous = history.popLast() else { throw MacTranscriptionError.invalidCheckpoint }
                    let review = try JSONDecoder.prometheusCloudDecoder.decode(MacSpeakerReview.self, from: previous)
                    try review.validate(current)
                    current.speakerReviewData = previous
                } else {
                    var review = try MacSpeakerReview.load(from: current)
                    let previous = review
                    try review.apply(edit, checkpoint: current)
                    guard review != previous else { return }
                    history.append(try JSONEncoder.prometheusCloudEncoder.encode(previous))
                    current.speakerReviewData = try JSONEncoder.prometheusCloudEncoder.encode(review)
                }
                current.speakerReviewUndo = Array(history.suffix(20))
            }
            errors[envelope.id] = nil
        } catch {
            errors[envelope.id] = "Não foi possível alterar os grupos. O estado pode ter mudado; confira as vozes e tente novamente."
        }
        transcription.endSpeakerIdentification(for: envelope.id)
        await transcription.load(envelope)
        await refreshPresentation(envelope, transcription: transcription)
    }
    private func update(_ fraction: Double, message: String, attempt: UUID) {
        guard activeAttempt == attempt else { return }
        progress = min(1, max(progress, fraction.isFinite ? fraction : 0))
        self.message = message
    }

    func rename(_ speaker: UUID, name: String, envelope: CloudRecordingEnvelope,
                transcription: MacTranscriptionCoordinator) async {
        guard !transcription.isBusy, let checkpoint = transcription.checkpoints[envelope.id],
              MacDiarizationPresentation.speakerIDs(in: checkpoint).contains(speaker) else { return }
        let name = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        do {
            _ = try await transcription.checkpointStore.update(for: envelope, transcriptID: checkpoint.transcriptID) {
                var names = $0.speakerNames ?? [:]
                names[speaker] = name
                $0.speakerNames = names
            }
            await transcription.load(envelope)
            errors[envelope.id] = nil
        } catch { errors[envelope.id] = "Não foi possível salvar o nome no Mac. Tente novamente." }
    }
}
