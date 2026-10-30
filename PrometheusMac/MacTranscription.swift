import AVFoundation
import Foundation
import Observation
import Speech

nonisolated enum MacTranscriptionError: LocalizedError {
    case unavailable, languageUnsupported, assetsNotReady, audioUnavailable, noSpeech, timedOut, invalidCheckpoint, insufficientContent
    var errorDescription: String? {
        switch self {
        case .unavailable: "A transcrição local da Apple não está disponível neste Mac."
        case .languageUnsupported: "O idioma desta reunião ainda não é compatível com a transcrição local neste Mac."
        case .assetsNotReady: "Os recursos do idioma ainda não estão prontos. Conecte o Mac à internet e tente novamente."
        case .audioUnavailable: "Baixe uma cópia do áudio original antes de transcrever no Mac."
        case .noSpeech: "Nenhuma fala foi reconhecida. O áudio e o progresso foram preservados."
        case .timedOut: "O reconhecimento não respondeu no tempo esperado. Você pode retomar a partir do último trecho salvo."
        case .invalidCheckpoint: "O progresso local não corresponde ao áudio desta reunião."
        case .insufficientContent: "O reconhecimento retornou pouco conteúdo para a duração desta reunião. A versão original e o progresso local foram preservados."
        }
    }
}

nonisolated struct MacTranscriptionCheckpoint: Codable, Sendable, Equatable {
    static let currentVersion = 1
    let schemaVersion: Int
    let recordingID: UUID
    let transcriptID: UUID
    let sourceAudio: CloudAudioDescriptor
    let sourceTranscriptID: UUID?
    let localeIdentifier: String
    let engineVersion: String
    let duration: TimeInterval
    var chunks: [[CloudTranscriptSegment]]
    var isComplete: Bool
    var analysis: CloudMeetingAnalysis? = nil
    // Apenas locais: perfis acústicos e nomes nunca entram no envelope CloudKit.
    var diarizationData: Data? = nil
    var diarizationComplete: Bool? = nil
    var speakerNames: [UUID: String]? = nil
    var speakerReviewData: Data? = nil
    var speakerReviewUndo: [Data]? = nil

    var transcript: CloudTranscript {
        let segments = chunks.flatMap { $0 }
        return CloudTranscript(id: transcriptID, languageIdentifier: localeIdentifier,
            engine: "SpeechAnalyzer on-device • Mac", engineVersion: engineVersion,
            text: segments.map(\.text).joined(separator: " "), segments: segments)
    }
    var totalChunks: Int {
        guard duration.isFinite else { return 1 }
        return max(1, Int(ceil(min(max(0, duration), 604_800) / 60)))
    }

    func matches(_ envelope: CloudRecordingEnvelope) -> Bool {
        schemaVersion == Self.currentVersion && recordingID == envelope.recordingID
            && sourceAudio == envelope.audio && duration.isFinite && duration > 0 && duration <= 604_800
            && chunks.count <= totalChunks && (!isComplete || chunks.count == totalChunks)
    }
}

actor MacTranscriptionStore {
    static let maximumCheckpointBytes = 64 * 1_024 * 1_024
    private let rootOverride: URL?
    init(root: URL? = nil) { rootOverride = root }

    func load(for envelope: CloudRecordingEnvelope) throws -> MacTranscriptionCheckpoint? {
        guard try !RecordingDeletionJournal.markerExists(envelope.recordingID) else { throw RecordingDeletionError.deleted }
        let url = try fileURL(for: envelope.recordingID)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= Self.maximumCheckpointBytes else {
            throw MacTranscriptionError.invalidCheckpoint
        }
        let checkpoint = try JSONDecoder.prometheusCloudDecoder.decode(MacTranscriptionCheckpoint.self, from: Data(contentsOf: url))
        guard checkpoint.matches(envelope) else { throw MacTranscriptionError.invalidCheckpoint }
        return checkpoint
    }

    func save(_ checkpoint: MacTranscriptionCheckpoint) throws {
        guard try !RecordingDeletionJournal.markerExists(checkpoint.recordingID) else { throw RecordingDeletionError.deleted }
        let data = try JSONEncoder.prometheusCloudEncoder.encode(checkpoint)
        guard data.count <= Self.maximumCheckpointBytes else { throw MacTranscriptionError.invalidCheckpoint }
        let url = try fileURL(for: checkpoint.recordingID)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        if try RecordingDeletionJournal.markerExists(checkpoint.recordingID) {
            try RecordingDeletionFiles.remove(url, beneath: url.deletingLastPathComponent())
            throw RecordingDeletionError.deleted
        }
    }

    /// Um fallback do iPhone cria outra origem, não outro áudio. Arquiva o
    /// checkpoint anterior e reaproveita os trechos, sem apagar uma revisão.
    func bindAutomaticSource(_ envelope: CloudRecordingEnvelope) throws {
        guard let previous = try load(for: envelope), previous.sourceTranscriptID != envelope.transcript?.id else { return }
        guard previous.speakerReviewData == nil, previous.speakerNames?.isEmpty ?? true else {
            throw MacTranscriptionError.invalidCheckpoint
        }
        let archive = try fileURL(for: envelope.id).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("TranscriptionArchives/\(envelope.id.uuidString.lowercased())/\(previous.transcriptID).json")
        try FileManager.default.createDirectory(at: archive.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: archive.path) {
            try JSONEncoder.prometheusCloudEncoder.encode(previous).write(to: archive, options: .atomic)
        }
        var rebound = MacTranscriptionCheckpoint(schemaVersion: previous.schemaVersion, recordingID: previous.recordingID,
            transcriptID: UUID(), sourceAudio: previous.sourceAudio, sourceTranscriptID: envelope.transcript?.id,
            localeIdentifier: previous.localeIdentifier, engineVersion: previous.engineVersion,
            duration: previous.duration, chunks: previous.chunks, isComplete: previous.isComplete)
        rebound.analysis = previous.analysis
        rebound.diarizationData = previous.diarizationData
        rebound.diarizationComplete = previous.diarizationComplete
        try save(rebound)
    }

    /// Leitura/mutação/gravação no mesmo actor, sem suspensão intermediária.
    /// Evita perder análise ou nomes ao persistir um checkpoint acústico.
    func update(for envelope: CloudRecordingEnvelope, transcriptID: UUID,
                mutate: @Sendable (inout MacTranscriptionCheckpoint) throws -> Void) throws -> MacTranscriptionCheckpoint {
        guard var latest = try load(for: envelope), latest.transcriptID == transcriptID else {
            throw MacTranscriptionError.invalidCheckpoint
        }
        try mutate(&latest)
        try save(latest)
        return latest
    }

    /// Prepara uma nova identificação sem modificar o áudio original.
    /// Não reaplica nomes por índice entre algoritmos diferentes.
    func restartSpeakerIdentification(for envelope: CloudRecordingEnvelope) throws {
        guard var latest = try load(for: envelope), latest.isComplete, latest.diarizationComplete == true, latest.diarizationData != nil else {
            throw MacTranscriptionError.invalidCheckpoint
        }
        latest.diarizationData = nil; latest.diarizationComplete = false
        latest.speakerNames = nil; latest.speakerReviewData = nil; latest.speakerReviewUndo = nil
        try save(latest)
    }

    private func fileURL(for id: UUID) throws -> URL {
        let root = try rootOverride ?? FileManager.default.url(for: .applicationSupportDirectory,
            in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("Prometheus/Transcriptions", isDirectory: true)
        return root.appendingPathComponent("\(id.uuidString.lowercased()).json")
    }
}

nonisolated protocol MacSpeechRecognizing: Sendable {
    func prepare(locale: String) async throws
    func recognize(url: URL, locale: String) async throws -> [CloudTranscriptSegment]
}

actor MacAppleSpeechRecognizer: MacSpeechRecognizing {
    static func resourceStatus(locale: String) async -> String {
        guard SpeechTranscriber.isAvailable else { return "Transcrição Apple indisponível neste Mac" }
        guard let resolved = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: locale)) else {
            return "Idioma \(locale) ainda não compatível neste Mac"
        }
        let module = SpeechTranscriber(locale: resolved, preset: .timeIndexedTranscriptionWithAlternatives)
        switch await AssetInventory.status(forModules: [module]) {
        case .installed: return "\(locale) · Recursos locais prontos"
        case .downloading: return "\(locale) · Recursos do idioma em download"
        case .supported: return "\(locale) · Os recursos serão preparados ao iniciar"
        case .unsupported: return "Idioma \(locale) indisponível neste Mac"
        @unknown default: return "Recursos locais ainda indisponíveis"
        }
    }

    func prepare(locale: String) async throws {
        guard SpeechTranscriber.isAvailable else { throw MacTranscriptionError.unavailable }
        guard let resolved = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: locale)) else {
            throw MacTranscriptionError.languageUnsupported
        }
        let module = SpeechTranscriber(locale: resolved, preset: .timeIndexedTranscriptionWithAlternatives)
        if await AssetInventory.status(forModules: [module]) != .installed {
            _ = try await AssetInventory.reserve(locale: resolved)
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
                try await request.downloadAndInstall()
            }
            guard await AssetInventory.status(forModules: [module]) == .installed else {
                throw MacTranscriptionError.assetsNotReady
            }
        }
    }

    func recognize(url: URL, locale: String) async throws -> [CloudTranscriptSegment] {
        guard let resolved = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: locale)) else {
            throw MacTranscriptionError.languageUnsupported
        }
        let module = SpeechTranscriber(locale: resolved, preset: .timeIndexedTranscriptionWithAlternatives)
        let analyzer = SpeechAnalyzer(modules: [module])
        // O watchdog acompanha a leitura E o término do stream de resultados.
        // Cancelar encerra o analyzer para que os filhos não fiquem bloqueados.
        return try await withTaskCancellationHandler {
            try await withThrowingTaskGroup(of: [CloudTranscriptSegment].self) { group in
                group.addTask {
                    let results = Task {
                        var segments: [CloudTranscriptSegment] = []
                        for try await result in module.results where result.isFinal {
                            let text = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !text.isEmpty else { continue }
                            segments.append(contentsOf: SpeechTimedTextSegmentation.segments(
                                from: result.text, fallbackRange: result.range).map {
                                CloudTranscriptSegment(id: UUID(), startTime: $0.startTime, endTime: $0.endTime,
                                    text: $0.text, speakerID: nil, confidence: $0.confidence)
                            })
                        }
                        return segments
                    }
                    do {
                        let file = try AVAudioFile(forReading: url)
                        if let end = try await analyzer.analyzeSequence(from: file) {
                            try await analyzer.finalizeAndFinish(through: end)
                        } else { await analyzer.cancelAndFinishNow() }
                        return try await results.value
                    } catch {
                        results.cancel()
                        await analyzer.cancelAndFinishNow()
                        throw error
                    }
                }
                group.addTask {
                    try await Task.sleep(for: .seconds(180))
                    await analyzer.cancelAndFinishNow()
                    throw MacTranscriptionError.timedOut
                }
                do {
                    guard let result = try await group.next() else { throw CancellationError() }
                    group.cancelAll()
                    return result
                } catch {
                    group.cancelAll()
                    await analyzer.cancelAndFinishNow()
                    throw error
                }
            }
        } onCancel: { Task { await analyzer.cancelAndFinishNow() } }
    }
}

/// Trechos de 60 s são materializados em buffers pequenos. O original é aberto
/// somente para leitura; cada trecho concluído é persistido antes do próximo.
actor MacTranscriptionEngine {
    private let recognizer: any MacSpeechRecognizing
    private let store: MacTranscriptionStore
    init(recognizer: any MacSpeechRecognizing = MacAppleSpeechRecognizer(), store: MacTranscriptionStore) {
        self.recognizer = recognizer
        self.store = store
    }

    func transcribe(envelope: CloudRecordingEnvelope, url: URL,
        progress: @escaping @Sendable (Int, Int, String) async -> Void) async throws -> MacTranscriptionCheckpoint {
        let file = try AVAudioFile(forReading: url)
        let rate = file.processingFormat.sampleRate
        let duration = Double(file.length) / rate
        guard rate.isFinite, rate > 0, duration.isFinite, duration > 0, duration <= 604_800 else { throw MacTranscriptionError.audioUnavailable }
        let locale = envelope.languageIdentifier ?? envelope.macWorkRequest?.languageIdentifier ?? envelope.transcript?.languageIdentifier ?? "pt-BR"
        var checkpoint = try await store.load(for: envelope) ?? MacTranscriptionCheckpoint(
            schemaVersion: 1, recordingID: envelope.recordingID, transcriptID: UUID(), sourceAudio: envelope.audio,
            sourceTranscriptID: envelope.transcript?.id, localeIdentifier: locale,
            engineVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            duration: duration, chunks: [], isComplete: false)
        if checkpoint.isComplete { return checkpoint }
        // Uma tentativa finalizada sem conteúdo utilizável pode ser repetida
        // manualmente; checkpoints parciais mantêm todos os trechos concluídos.
        if checkpoint.chunks.count == checkpoint.totalChunks {
            checkpoint.chunks = []
            try await store.save(checkpoint)
        }
        await progress(checkpoint.chunks.count, checkpoint.totalChunks, "Preparando recursos locais de \(locale)")
        try await recognizer.prepare(locale: checkpoint.localeIdentifier)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("prometheus-stt-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        while checkpoint.chunks.count < checkpoint.totalChunks {
            try Task.checkCancellation()
            let index = checkpoint.chunks.count
            await progress(index, checkpoint.totalChunks, "Transcrevendo trecho \(index + 1) de \(checkpoint.totalChunks)")
            let startFrame = AVAudioFramePosition(Double(index) * 60 * rate)
            let count = min(file.length - startFrame, AVAudioFramePosition(60 * rate))
            let chunkURL = directory.appendingPathComponent("chunk.caf")
            try materialize(file: file, from: startFrame, frames: count, to: chunkURL)
            let recognized = try await recognizer.recognize(url: chunkURL, locale: checkpoint.localeIdentifier)
            try Task.checkCancellation()
            let offset = Double(index) * 60
            let segments = recognized.compactMap { segment -> CloudTranscriptSegment? in
                let start = max(0, segment.startTime) + offset
                let end = min(duration, max(segment.startTime, segment.endTime) + offset)
                guard start.isFinite, end.isFinite, end >= start, start <= duration else { return nil }
                return CloudTranscriptSegment(id: segment.id, startTime: start, endTime: end,
                    text: segment.text, speakerID: nil, confidence: segment.confidence)
            }
            checkpoint.chunks.append(segments)
            try await store.save(checkpoint)
            await progress(checkpoint.chunks.count, checkpoint.totalChunks,
                "\(checkpoint.chunks.count) de \(checkpoint.totalChunks) trechos salvos")
        }
        guard !checkpoint.transcript.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MacTranscriptionError.noSpeech
        }
        guard duration < 300 || (checkpoint.transcript.text.count >= 20 && checkpoint.transcript.segments.count >= 2) else {
            throw MacTranscriptionError.insufficientContent
        }
        checkpoint.isComplete = true
        try await store.save(checkpoint)
        return checkpoint
    }

    private func materialize(file: AVAudioFile, from: AVAudioFramePosition,
        frames: AVAudioFramePosition, to url: URL) throws {
        file.framePosition = from
        let output = try AVAudioFile(forWriting: url, settings: file.processingFormat.settings,
            commonFormat: file.processingFormat.commonFormat, interleaved: file.processingFormat.isInterleaved)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 8_192) else {
            throw MacTranscriptionError.audioUnavailable
        }
        var remaining = frames
        while remaining > 0 {
            try Task.checkCancellation()
            try file.read(into: buffer, frameCount: AVAudioFrameCount(min(remaining, 8_192)))
            guard buffer.frameLength > 0 else { throw MacTranscriptionError.audioUnavailable }
            try output.write(from: buffer)
            remaining -= AVAudioFramePosition(buffer.frameLength)
        }
    }
}

@MainActor @Observable
final class MacTranscriptionCoordinator {
    private let recognizer: any MacSpeechRecognizing
    private let store: MacTranscriptionStore
    private let analyzer: any MacMeetingAnalyzing
    private var task: Task<Void, Never>?
    private(set) var activeRecordingID: UUID?
    private(set) var analyzingRecordingID: UUID?
    private(set) var identifyingSpeakersRecordingID: UUID?
    var isBusy: Bool { activeRecordingID != nil || analyzingRecordingID != nil || identifyingSpeakersRecordingID != nil }
    var checkpointStore: MacTranscriptionStore { store }
    private(set) var checkpoints: [UUID: MacTranscriptionCheckpoint] = [:]
    private(set) var progress = 0.0
    private(set) var message = ""
    private(set) var errors: [UUID: String] = [:]
    private var forgottenRecordingIDs = Set<UUID>()

    init(store: MacTranscriptionStore = MacTranscriptionStore(), analyzer: any MacMeetingAnalyzing = MacRefinementEngine(),
         recognizer: any MacSpeechRecognizing = MacAppleSpeechRecognizer()) {
        self.store = store
        self.analyzer = analyzer
        self.recognizer = recognizer
    }

    func load(_ envelope: CloudRecordingEnvelope) async {
        let id = envelope.recordingID
        guard activeRecordingID != id, analyzingRecordingID != id, identifyingSpeakersRecordingID != id,
              !forgottenRecordingIDs.contains(id) else { return }
        let previous = checkpoints[id]
        do {
            let loaded = try await store.load(for: envelope)
            guard activeRecordingID != id, analyzingRecordingID != id, identifyingSpeakersRecordingID != id,
                  !forgottenRecordingIDs.contains(id), checkpoints[id] == previous else { return }
            checkpoints[id] = loaded
        }
        catch { errors[envelope.recordingID] = error.localizedDescription }
    }

    func start(_ envelope: CloudRecordingEnvelope, url: URL) {
        guard !isBusy else { return }
        activeRecordingID = envelope.recordingID
        errors[envelope.recordingID] = nil
        message = "Preparando áudio local"
        progress = 0
        let engine = MacTranscriptionEngine(recognizer: recognizer, store: store)
        task = Task { [self] in
            defer { activeRecordingID = nil; task = nil }
            do {
                let result = try await engine.transcribe(envelope: envelope, url: url) { [weak self] done, total, message in
                    await self?.update(done: done, total: total, message: message)
                }
                checkpoints[envelope.recordingID] = result
            } catch is CancellationError {
                errors[envelope.recordingID] = "Processamento pausado. Retome para continuar do último trecho salvo."
                await loadProgress(envelope)
            } catch {
                errors[envelope.recordingID] = error.localizedDescription
                await loadProgress(envelope)
            }
        }
    }

    func cancel() { task?.cancel() }

    func forgetDeletedRecordings(_ ids: Set<UUID>) {
        forgottenRecordingIDs.formUnion(ids)
        if let activeRecordingID, ids.contains(activeRecordingID) { cancel() }
        if let analyzingRecordingID, ids.contains(analyzingRecordingID) { cancel() }
        for id in ids { checkpoints.removeValue(forKey: id); errors.removeValue(forKey: id) }
    }

    func analyze(_ envelope: CloudRecordingEnvelope, profile: MacRefinementProfile = .quality) {
        guard !isBusy,
              let checkpoint = checkpoints[envelope.recordingID], checkpoint.isComplete,
              checkpoint.matches(envelope), checkpoint.analysis == nil else { return }
        analyzingRecordingID = envelope.recordingID
        errors[envelope.recordingID] = nil
        task = Task { [self] in
            defer { analyzingRecordingID = nil; task = nil }
            do {
                let analysis = try await analyzer.refine(transcript: checkpoint.transcript, profile: profile, context: envelope.analysisContext)
                try Task.checkCancellation()
                guard checkpoints[envelope.recordingID]?.transcriptID == checkpoint.transcriptID else {
                    throw MacTranscriptionError.invalidCheckpoint
                }
                let updated = try await store.update(for: envelope, transcriptID: checkpoint.transcriptID) {
                    $0.analysis = analysis
                }
                checkpoints[envelope.recordingID] = updated
            } catch is CancellationError {
                errors[envelope.recordingID] = "Geração cancelada. A transcrição continua salva."
            } catch {
                errors[envelope.recordingID] = "A transcrição foi preservada. " + error.localizedDescription
            }
        }
    }

    func beginSpeakerIdentification(for recordingID: UUID) -> Bool {
        guard !isBusy else { return false }
        identifyingSpeakersRecordingID = recordingID
        return true
    }
    func endSpeakerIdentification(for recordingID: UUID) {
        if identifyingSpeakersRecordingID == recordingID { identifyingSpeakersRecordingID = nil }
    }
    private func update(done: Int, total: Int, message: String) {
        self.progress = Double(done) / Double(max(1, total))
        self.message = message
    }
    private func loadProgress(_ envelope: CloudRecordingEnvelope) async {
        let loaded = try? await store.load(for: envelope)
        guard !forgottenRecordingIDs.contains(envelope.id) else { return }
        checkpoints[envelope.recordingID] = loaded
    }
}
