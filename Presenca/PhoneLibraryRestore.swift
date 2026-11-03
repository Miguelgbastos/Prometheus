#if os(iOS)
import Foundation
import SwiftData
import AVFAudio
import CryptoKit
import Darwin

nonisolated enum LibraryRestoreError: LocalizedError {
    case incomplete, changed, busy, unsupported, pendingEdits, recovery
    var errorDescription: String? {
        switch self {
        case .incomplete: "Esta etapa restaura somente backups completos com audio.m4a. O arquivo escolhido foi preservado."
        case .changed: "O backup ou a biblioteca mudou. Prepare a revisão novamente antes de restaurar."
        case .busy: "Finalize a gravação e aguarde a outra restauração terminar."
        case .unsupported: "Há dados ou um volume de resultados que esta versão ainda não restaura com segurança. Nada foi importado."
        case .pendingEdits: "Há alterações locais ainda não salvas. Conclua a edição antes de restaurar."
        case .recovery: "Não foi possível conferir uma restauração anterior. Os arquivos foram preservados; nenhuma nova importação foi iniciada."
        }
    }
}

nonisolated struct LibraryRestorePlan: Sendable {
    struct Item: Codable, Sendable, Equatable, Identifiable {
        let sourceID: UUID
        let id: UUID
        let title: String
        let checksum: String
        let byteCount: UInt64
        let documentHash: String
        var fileName: String { "restored-\(id.uuidString.lowercased()).m4a" }
    }
    let id: UUID
    let items: [Item]
    let skippedCount: Int
    let stage: LibraryBackupStage
}

nonisolated struct LibraryRestoreReceipt: Codable, Sendable {
    var schemaVersion = 1
    let id: UUID
    let items: [LibraryRestorePlan.Item]
    var completed = false
}

nonisolated struct ValidatedLibraryRestorePlan: Sendable {
    let review: LibraryRestorePlan
    fileprivate init(_ plan: LibraryRestorePlan) { review = plan }
}

/// Todas as escritas de banco ocorrem sem suspensão entre a revalidação e o
/// save. O contexto precisa estar limpo: rollback nunca descarta outra edição.
@MainActor enum PhoneLibraryRestore {
    private static var committing = false
    nonisolated static func supportRoot() throws -> URL {
        try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
    }
    nonisolated static func stageRoot(_ support: URL) -> URL { support.appendingPathComponent("LibraryRestoreStaging", isDirectory: true) }
    nonisolated static func journalRoot(_ support: URL) -> URL { support.appendingPathComponent("LibraryRestoreJournal", isDirectory: true) }
    nonisolated static func audioRoot(_ support: URL) -> URL { support.appendingPathComponent("OriginalAudio", isDirectory: true) }

    static func plan(stage: LibraryBackupStage, in context: ModelContext, support: URL) throws -> LibraryRestorePlan {
        guard stage.inspection.includesAudio else { throw LibraryRestoreError.incomplete }
        guard stage.documents.count <= 20 else { throw LibraryRestoreError.unsupported }
        let records = try context.fetch(FetchDescriptor<Recording>())
        let existing = Set(records.map(\.id)), hashes = Set(records.compactMap { $0.audioAsset?.checksum?.lowercased() })
        let receipts = try readReceipts(support: support)
        let recoveredSources = Set(receipts.flatMap(\.items).filter { existing.contains($0.id) }.map(\.sourceID))
        var pendingHashes = hashes, items: [LibraryRestorePlan.Item] = [], skipped = 0, nodes = 0
        for document in stage.documents {
            let name = "recordings/\(document.recordingID.uuidString.lowercased())/audio.m4a"
            guard let audio = stage.files.first(where: { $0.path == name }) else { throw LibraryRestoreError.incomplete }
            if existing.contains(document.recordingID) || recoveredSources.contains(document.recordingID) || pendingHashes.contains(audio.sha256) {
                skipped += 1; continue
            }
            try validate(document)
            let prefix = "recordings/\(document.recordingID.uuidString.lowercased())/"
            guard stage.files.filter({ $0.path.hasPrefix(prefix) }).allSatisfy({
                let name = String($0.path.dropFirst(prefix.count))
                return ["audio.m4a", "meeting.json", "notes.txt", "transcripts.txt"].contains(name) || name.hasPrefix("parts/") || LibraryBackupOriginals.valid(name)
            }), document.macVersions.allSatisfy({
                $0.sourceAudio.format == "m4a" && $0.sourceAudio.duration == document.duration
                    && $0.sourceAudio.totalBytes == Int64(audio.byteCount)
                    && ($0.sourceAudio.checksum == nil || $0.sourceAudio.checksum == audio.sha256)
            }) else { throw LibraryRestoreError.unsupported }
            nodes += document.transcripts.reduce(0) { $0 + 1 + $1.segments.count }
                + document.analyses.reduce(0) { $0 + 1 + $1.value.items.count } + document.speakers.count + document.results.count
            guard nodes <= 20_000 else { throw LibraryRestoreError.unsupported }
            items.append(.init(sourceID: document.recordingID, id: UUID(), title: document.title,
                checksum: audio.sha256, byteCount: audio.byteCount,
                documentHash: try digest(document)))
            pendingHashes.insert(audio.sha256)
        }
        return .init(id: UUID(), items: items, skippedCount: skipped, stage: stage)
    }

    /// AVAudioFile nunca abre bytes antes da extração e dos hashes. Só são
    /// aceitos M4A decodificáveis com duração compatível, sem reencodar.
    nonisolated static func validateAudio(_ plan: LibraryRestorePlan) throws -> ValidatedLibraryRestorePlan {
        for item in plan.items {
            try Task.checkCancellation()
            let url = plan.stage.directory.appendingPathComponent("recordings/\(item.sourceID.uuidString.lowercased())/audio.m4a")
            let file = try AVAudioFile(forReading: url)
            let rate = file.processingFormat.sampleRate
            guard rate.isFinite, (8_000...192_000).contains(rate), file.length > 0,
                  file.processingFormat.channelCount > 0, file.processingFormat.channelCount <= 8,
                  file.fileFormat.streamDescription.pointee.mFormatID == kAudioFormatMPEG4AAC,
                  let doc = plan.stage.documents.first(where: { $0.recordingID == item.sourceID }) else { throw LibraryRestoreError.incomplete }
            let duration = Double(file.length) / rate
            guard duration.isFinite, abs(duration - doc.duration) <= 1 else { throw LibraryRestoreError.changed }
            guard let probe = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 1_024) else { throw LibraryRestoreError.incomplete }
            try file.read(into: probe, frameCount: AVAudioFrameCount(min(file.length, 1_024)))
            guard probe.frameLength > 0 else { throw LibraryRestoreError.incomplete }
            let handle = try FileHandle(forReadingFrom: url); defer { try? handle.close() }
            var hash = SHA256(), bytes: UInt64 = 0
            while let data = try handle.read(upToCount: 1_048_576), !data.isEmpty {
                try Task.checkCancellation(); hash.update(data: data); bytes += UInt64(data.count)
            }
            guard bytes == item.byteCount, hash.finalize().map({ String(format: "%02x", $0) }).joined() == item.checksum else { throw LibraryRestoreError.changed }
            let parts = url.deletingLastPathComponent().appendingPathComponent("parts")
            if FileManager.default.fileExists(atPath: parts.path) {
                let manifest = try M4AContinuationManifest.read(parts)
                let names = Set(try FileManager.default.contentsOfDirectory(atPath: parts.path))
                guard names.isSubset(of: Set(manifest.partNames + [M4AContinuationManifest.fileName])) else { throw LibraryRestoreError.unsupported }
            }
        }
        return .init(plan)
    }

    @discardableResult static func commit(_ validated: ValidatedLibraryRestorePlan, in context: ModelContext, support: URL,
                                         captureIsActive: () -> Bool,
                                         beforeSave: () throws -> Void = {}, afterSave: () throws -> Void = {},
                                         transferRevision: UUID? = nil, transferOrigin: CloudRecordingEnvelope? = nil) throws -> Int {
        let plan = validated.review
        if transferRevision != nil {
            guard plan.items.count == 1, plan.items.allSatisfy({ $0.id == $0.sourceID }) else { throw LibraryRestoreError.unsupported }
        }
        if let transferOrigin {
            guard let manifest = transferOrigin.restoredTransferManifest,
                  try manifest.revisionID == transferRevision,
                  plan.items.first?.id == transferOrigin.recordingID else { throw LibraryRestoreError.unsupported }
        }
        guard !committing, !captureIsActive() else { throw LibraryRestoreError.busy }
        guard !context.hasChanges else { throw LibraryRestoreError.pendingEdits }
        committing = true; defer { committing = false }
        try Task.checkCancellation()
        let fresh = try self.plan(stage: plan.stage, in: context, support: support)
        guard Set(fresh.items.map(\.sourceID)) == Set(plan.items.map(\.sourceID)), fresh.skippedCount == plan.skippedCount,
              Set(plan.items.map(\.id)).count == plan.items.count else { throw LibraryRestoreError.changed }
        if plan.items.isEmpty { return 0 }
        let existingRecords = try context.fetch(FetchDescriptor<Recording>())
        let existingIDs = Set(existingRecords.map(\.id))
        let existingPaths = Set(existingRecords.map { $0.originalAudioURL.standardizedFileURL.path })
        guard plan.items.allSatisfy({ !existingIDs.contains($0.id) }),
              plan.items.allSatisfy({ !existingPaths.contains(audioRoot(support).appendingPathComponent($0.fileName).path) }),
              try plan.items.allSatisfy({ try !RecordingDeletionJournal.markerExists($0.id) }) else { throw LibraryRestoreError.changed }
        for item in plan.items {
            guard let doc = plan.stage.documents.first(where: { $0.recordingID == item.sourceID }),
                  try digest(doc) == item.documentHash else { throw LibraryRestoreError.changed }
        }
        let manager = FileManager.default, audio = audioRoot(support), journals = journalRoot(support)
        for root in [audio, journals] {
            try manager.createDirectory(at: root, withIntermediateDirectories: true)
            guard try root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else { throw LibraryRestoreError.recovery }
        }
        let folder = journals.appendingPathComponent(plan.id.uuidString, isDirectory: true)
        guard mkdir(folder.path, S_IRWXU) == 0 else { throw LibraryRestoreError.recovery }
        try manager.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: folder.path)
        var receipt = LibraryRestoreReceipt(id: plan.id, items: plan.items)
        let receiptURL = folder.appendingPathComponent("receipt.json")
        try LibraryBackupBuilder.encoder().encode(receipt).write(to: receiptURL, options: .atomic)
        var moved: [URL] = []
        let autosave = context.autosaveEnabled; context.autosaveEnabled = false
        defer { context.autosaveEnabled = autosave }
        do {
            for item in plan.items {
                let source = plan.stage.directory.appendingPathComponent("recordings/\(item.sourceID.uuidString.lowercased())")
                let destination = audio.appendingPathComponent(item.fileName)
                // moveItem não substitui arquivo existente; não criamos o path
                // a partir de títulos ou nomes de entrada não confiáveis.
                try manager.moveItem(at: source.appendingPathComponent("audio.m4a"), to: destination)
                moved.append(destination)
                let originals = source.appendingPathComponent("originals")
                if manager.fileExists(atPath: originals.path) {
                    let finalOriginals = destination.appendingPathExtension("originals")
                    try manager.moveItem(at: originals, to: finalOriginals); moved.append(finalOriginals)
                }
                let parts = source.appendingPathComponent("parts")
                if manager.fileExists(atPath: parts.path) {
                    let finalParts = destination.appendingPathExtension("parts")
                    try manager.moveItem(at: parts, to: finalParts); moved.append(finalParts)
                }
                guard let doc = plan.stage.documents.first(where: { $0.recordingID == item.sourceID }) else { throw LibraryRestoreError.changed }
                let recording = try makeRecording(doc, item: item, audioURL: destination, preserveIDs: transferRevision != nil)
                if let transferRevision { recording.processingJobs.first?.id = transferRevision }
                if let transferOrigin {
                    recording.cloudSourceEnvelopeData = try JSONEncoder.prometheusCloudEncoder.encode(transferOrigin)
                    recording.audioAsset?.cloudStatusRaw = CloudRecordingSyncState.synced.rawValue
                }
                context.insert(recording)
            }
            try beforeSave() // ponto de injeção usado pelos testes de rollback
            try context.save()
            try afterSave()
        } catch {
            context.rollback()
            // Consulta independente antes de limpar: erro ambíguo de save
            // nunca autoriza apagar áudio de uma reunião já persistida.
            let check = ModelContext(context.container)
            let saved = Set(try check.fetch(FetchDescriptor<Recording>()).map(\.id))
            if plan.items.allSatisfy({ !saved.contains($0.id) }) {
                for url in moved.reversed() { try? RecordingDeletionFiles.remove(url, beneath: audio) }
                try? manager.removeItem(at: folder)
            }
            throw error
        }
        receipt.completed = true
        // O banco confirmado é a fonte de verdade. Se o recibo final falhar,
        // o recibo preparado já permite deduplicar e recuperar na próxima vez.
        try? LibraryBackupBuilder.encoder().encode(receipt).write(to: receiptURL, options: .atomic)
        return plan.items.count
    }

    static func recover(in context: ModelContext, support: URL) throws {
        guard !context.hasChanges else { throw LibraryRestoreError.pendingEdits }
        let records = try context.fetch(FetchDescriptor<Recording>())
        let existing = Set(records.map(\.id)), paths = Set(records.map { $0.originalAudioURL.standardizedFileURL.path })
        let audio = audioRoot(support)
        for var receipt in try readReceipts(support: support) where !receipt.completed {
            let present = receipt.items.filter { existing.contains($0.id) }.count
            let folder = journalRoot(support).appendingPathComponent(receipt.id.uuidString)
            if present == receipt.items.count {
                receipt.completed = true
                try LibraryBackupBuilder.encoder().encode(receipt).write(to: folder.appendingPathComponent("receipt.json"), options: .atomic)
            } else if present == 0 {
                for item in receipt.items {
                    guard !paths.contains(audio.appendingPathComponent(item.fileName).path) else { throw LibraryRestoreError.recovery }
                    try RecordingDeletionFiles.remove(audio.appendingPathComponent(item.fileName), beneath: audio)
                    try RecordingDeletionFiles.remove(audio.appendingPathComponent(item.fileName).appendingPathExtension("parts"), beneath: audio)
                    try RecordingDeletionFiles.remove(audio.appendingPathComponent(item.fileName).appendingPathExtension("originals"), beneath: audio)
                }
                try FileManager.default.removeItem(at: folder)
            } else { throw LibraryRestoreError.recovery }
        }
    }

    private static func readReceipts(support: URL) throws -> [LibraryRestoreReceipt] {
        let root = journalRoot(support), manager = FileManager.default
        guard manager.fileExists(atPath: root.path) else { return [] }
        guard try root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else { throw LibraryRestoreError.recovery }
        return try manager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).compactMap { folder in
            guard let id = UUID(uuidString: folder.lastPathComponent),
                  try folder.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey]).isSymbolicLink == false,
                  try folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else { throw LibraryRestoreError.recovery }
            let file = folder.appendingPathComponent("receipt.json")
            if !manager.fileExists(atPath: file.path) {
                guard try manager.contentsOfDirectory(atPath: folder.path).isEmpty else { throw LibraryRestoreError.recovery }; return nil
            }
            let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard values.isRegularFile == true, values.isSymbolicLink == false, (values.fileSize ?? Int.max) <= 1_048_576 else { throw LibraryRestoreError.recovery }
            let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
            let receipt = try decoder.decode(LibraryRestoreReceipt.self, from: Data(contentsOf: file))
            guard receipt.schemaVersion == 1, receipt.id == id, !receipt.items.isEmpty, receipt.items.count <= 20,
                  Set(receipt.items.map(\.id)).count == receipt.items.count,
                  Set(receipt.items.map(\.sourceID)).count == receipt.items.count else { throw LibraryRestoreError.recovery }
            return receipt
        }
    }
    nonisolated private static func digest(_ document: LibraryBackupDocument) throws -> String {
        SHA256.hash(data: try LibraryBackupBuilder.encoder().encode(document)).map { String(format: "%02x", $0) }.joined()
    }
    nonisolated private static func validate(_ doc: LibraryBackupDocument) throws {
        guard doc.isValid, doc.duration > 0, doc.duration <= 604_800,
              Set(doc.speakers.map(\.id)).count == doc.speakers.count,
              Set(doc.transcripts.flatMap(\.segments).map(\.id)).count == doc.transcripts.flatMap(\.segments).count,
              Set(doc.analyses.flatMap({ $0.value.items }).map(\.id)).count == doc.analyses.flatMap({ $0.value.items }).count else { throw LibraryRestoreError.unsupported }
        for transcript in doc.transcripts {
            guard doc.transcriptCompleteness[transcript.id.uuidString] != false else { throw LibraryRestoreError.unsupported }
            var previous: TimeInterval = 0
            for segment in transcript.segments {
                guard segment.startTime.isFinite, segment.endTime.isFinite, segment.startTime >= previous,
                      segment.endTime >= segment.startTime, segment.endTime <= doc.duration + 2,
                      segment.confidence.map({ $0.isFinite && (0...1).contains($0) }) ?? true else { throw LibraryRestoreError.unsupported }
                previous = segment.startTime
            }
        }
        guard doc.results.allSatisfy({ ["initial", "refined"].contains($0.kind) }),
              doc.analyses.flatMap({ $0.value.items }).allSatisfy({
                  ["keyPoint", "topic", "decision", "actionItem", "followUp"].contains($0.kind)
                    && ($0.sourceTimestamp.map { $0.isFinite && $0 >= 0 && $0 <= doc.duration + 2 } ?? true)
              }), doc.macVersions.allSatisfy({ $0.isValid(for: doc.recordingID, audio: $0.sourceAudio, transcriptID: $0.sourceTranscriptID) }) else { throw LibraryRestoreError.unsupported }
    }

    private static func makeRecording(_ doc: LibraryBackupDocument, item: LibraryRestorePlan.Item, audioURL: URL, preserveIDs: Bool = false) throws -> Recording {
        func id(_ original: UUID) -> UUID { preserveIDs ? original : CloudMacTranscription.contentID(Data("restore|\(item.id)|\(original)".utf8)) }
        func transcript(_ value: CloudTranscript) -> CloudTranscript {
            .init(id: id(value.id), languageIdentifier: value.languageIdentifier, engine: value.engine, engineVersion: value.engineVersion,
                text: value.text, segments: value.segments.map { .init(id: id($0.id), startTime: $0.startTime, endTime: $0.endTime,
                    text: $0.text, speakerID: $0.speakerID.map(id), confidence: $0.confidence) })
        }
        func analysis(_ value: CloudMeetingAnalysis) -> CloudMeetingAnalysis {
            .init(id: id(value.id), summary: value.summary, items: value.items.map { .init(id: id($0.id), kind: $0.kind, text: $0.text,
                sourceTimestamp: $0.sourceTimestamp, assignee: $0.assignee, dueDate: $0.dueDate, organizer: $0.organizer) })
        }
        let recording = Recording(title: doc.title, createdAt: doc.createdAt, duration: doc.duration,
            originalAudioPath: RecordingFileManager.persistentPath(for: audioURL), captureSessionID: item.id)
        recording.id = item.id; recording.startedAt = doc.startedAt; recording.endedAt = doc.endedAt
        recording.captureTimeZoneIdentifier = doc.timeZoneIdentifier; recording.notes = doc.notes
        let asset = AudioAsset(relativeFilePath: recording.originalAudioPath, fileSize: Int64(item.byteCount), duration: doc.duration, checksum: item.checksum)
        asset.recording = recording; recording.audioAsset = asset
        var sources = doc.transcripts
        let selectedSource = doc.macVersions.first(where: { $0.id == doc.selectedTranscriptID })?.sourceTranscriptID ?? doc.selectedTranscriptID
        if let selected = selectedSource, let index = sources.firstIndex(where: { $0.id == selected }) {
            sources.append(sources.remove(at: index))
        }
        for (offset, value) in sources.enumerated() {
            let value = transcript(value)
            let model = Transcript(languageIdentifier: value.languageIdentifier, engine: value.engine, engineVersion: value.engineVersion, text: value.text)
            model.id = value.id; model.createdAt = doc.createdAt.addingTimeInterval(Double(offset)); model.recording = recording
            model.segments = value.segments.map { value in
                let segment = TranscriptSegment(startTime: value.startTime, endTime: value.endTime, text: value.text,
                    speakerID: value.speakerID, confidence: value.confidence)
                segment.id = value.id; segment.transcript = model; return segment
            }
            recording.transcripts.append(model)
        }
        recording.detectedLanguageIdentifier = sources.last?.languageIdentifier
        recording.speakers = doc.speakers.map { value in
            let model = Speaker(id: id(value.id), displayName: value.displayName, localLabel: value.localLabel, manuallyAdjusted: value.manuallyAdjusted)
            model.recording = recording; return model
        }
        for value in doc.analyses {
            let model = MeetingAnalysis(summary: value.value.summary, sourceTranscriptID: value.sourceTranscriptID.map(id))
            model.id = id(value.value.id); model.createdAt = value.createdAt ?? doc.createdAt; model.recording = recording
            model.items = try value.value.items.map { value in
                guard let kind = AnalysisItemKind(rawValue: value.kind) else { throw LibraryRestoreError.unsupported }
                let child = AnalysisItem(kind: kind, text: value.text, sourceTimestamp: value.sourceTimestamp, assignee: value.assignee, dueDate: value.dueDate)
                child.id = id(value.id); child.organizerData = try value.organizer.map { try JSONEncoder.prometheusCloudEncoder.encode($0) }; child.analysis = model
                return child
            }
            recording.analyses.append(model)
        }
        let job = ProcessingJob(recording: recording, profile: .balanced, shouldPreferMac: false)
        job.pipelineVersion = TranscriptionPipelineVersion.restoredLibrary
        job.stateRaw = JobState.completed.rawValue; job.completedAt = .now
        if sources.isEmpty && doc.macVersions.isEmpty {
            job.stateRaw = JobState.failed.rawValue; job.lastErrorRetryable = false
            job.lastErrorMessage = "Áudio restaurado sem transcrição. Toque em Processar agora quando desejar."
        }
        for value in doc.results {
            let result = ProcessingResult(kind: ResultKind(rawValue: value.kind) ?? .initial,
                transcript: value.transcript, summary: value.summary, profile: ProcessingProfile(rawValue: value.profile ?? "") ?? .balanced)
            result.id = id(value.id); result.createdAt = value.createdAt; result.sourceTranscriptID = value.sourceTranscriptID.map(id); result.job = job
            result.profileRaw = value.profile
            result.pipelineVersion = nil // o formato portátil não exportava esta versão
            job.results.append(result)
        }
        for value in doc.macVersions {
            let version = CloudMacTranscription(schemaVersion: value.schemaVersion, recordingID: recording.id,
                sourceTranscriptID: value.sourceTranscriptID.map(id), sourceAudio: value.sourceAudio, createdAt: value.createdAt,
                transcript: transcript(value.transcript), analysis: value.analysis.map(analysis),
                speakers: value.speakers?.map { .init(id: id($0.id), displayName: $0.displayName, localLabel: $0.localLabel, manuallyAdjusted: $0.manuallyAdjusted) })
            let result: ProcessingResult
            if let existing = job.results.first(where: { $0.id == version.id }) { result = existing }
            else { result = ProcessingResult(kind: .refined); result.id = version.id; result.pipelineVersion = nil; result.job = job; job.results.append(result) }
            result.sourceTranscriptID = version.sourceTranscriptID
            result.macTranscriptionData = try JSONEncoder.prometheusCloudEncoder.encode(version)
            if doc.selectedTranscriptID == value.id {
                recording.preferredTranscriptChoiceData = try JSONEncoder().encode(MeetingVersionChoice(id: UUID(), recordingID: recording.id,
                    resultID: result.id, sourceTranscriptID: version.sourceTranscriptID, audioIdentity: .init(recording)))
            }
        }
        recording.processingJobs = [job]
        return recording
    }
}
#endif
