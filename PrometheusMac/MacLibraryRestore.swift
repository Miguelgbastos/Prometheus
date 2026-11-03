import AVFoundation
import CryptoKit
import Foundation

nonisolated struct MacLibraryRestorePlan: Sendable {
    struct Item: Codable, Sendable, Identifiable, Equatable {
        let id: UUID
        let sourceID: UUID
        let checksum: String
        let byteCount: UInt64
        let document: LibraryBackupDocument
    }
    let id: UUID
    let stage: LibraryBackupStage
    let items: [Item]
    let skipped: Int
}

nonisolated enum MacLibraryRestoreError: LocalizedError {
    case changed, unsupported, recovery
    var errorDescription: String? {
        switch self {
        case .changed: "A biblioteca ou o backup mudou. Prepare a revisão novamente. Nenhuma gravação existente foi substituída."
        case .unsupported: "Este backup não pode ser restaurado nesta etapa. Use um backup completo com até 20 reuniões e áudio M4A válido."
        case .recovery: "Uma restauração anterior precisa ser conferida. Os arquivos foram preservados."
        }
    }
}

/// O mesmo ator que publica capturas serializa a publicação da restauração.
/// O índice de commit só aparece depois de TODOS os áudios/documentos estarem
/// no destino. Uma queda anterior deixa pastas invisíveis, nunca meia biblioteca.
extension MacLocalRecordingStore {
    func restorePlan(_ stage: LibraryBackupStage, known: [CloudRecordingEnvelope]) throws -> MacLibraryRestorePlan {
        guard stage.inspection.includesAudio, stage.documents.count <= 20 else { throw MacLibraryRestoreError.unsupported }
        try recoverRestore()
        let local = try closedRecordings().map(\.envelope)
        let current = known + local
        let ids = Set(current.map(\.id))
        var hashes = Set(current.compactMap { $0.audio.checksum })
        let receipts = try restoreReceipts()
        let sources = Set(receipts.flatMap(\.items).filter { ids.contains($0.id) }.map(\.sourceID))
        var items: [MacLibraryRestorePlan.Item] = [], skipped = 0
        for doc in stage.documents {
            let path = "recordings/\(doc.recordingID.uuidString.lowercased())/audio.m4a"
            guard let audio = stage.files.first(where: { $0.path == path }) else { throw MacLibraryRestoreError.unsupported }
            if ids.contains(doc.recordingID) || sources.contains(doc.recordingID) || hashes.contains(audio.sha256) {
                skipped += 1; continue
            }
            try MacRestoreDocument.validate(doc)
            guard doc.macVersions.allSatisfy({ $0.sourceAudio.format == "m4a" && $0.sourceAudio.duration == doc.duration
                && $0.sourceAudio.totalBytes == Int64(audio.byteCount)
                && ($0.sourceAudio.checksum == nil || $0.sourceAudio.checksum == audio.sha256) }) else { throw MacLibraryRestoreError.unsupported }
            items.append(.init(id: UUID(), sourceID: doc.recordingID, checksum: audio.sha256,
                byteCount: audio.byteCount, document: doc))
            hashes.insert(audio.sha256)
        }
        guard items.reduce(0, { total, item in
            let doc = item.document
            return total + doc.transcripts.reduce(0, { $0 + 1 + $1.segments.count })
                + doc.macVersions.reduce(0, { $0 + 1 + $1.transcript.segments.count + ($1.analysis?.items.count ?? 0) })
                + doc.analyses.reduce(0, { $0 + 1 + $1.value.items.count }) + doc.speakers.count + doc.results.count
        }) <= 20_000 else {
            throw MacLibraryRestoreError.unsupported
        }
        return .init(id: UUID(), stage: stage, items: items, skipped: skipped)
    }

    func restore(_ plan: MacLibraryRestorePlan, known: [CloudRecordingEnvelope],
                 beforePublish: @Sendable () throws -> Void = {}) throws -> Int {
        let fresh = try restorePlan(plan.stage, known: known)
        guard fresh.skipped == plan.skipped, Set(fresh.items.map(\.sourceID)) == Set(plan.items.map(\.sourceID)),
              plan.items.allSatisfy({ item in fresh.items.contains { $0.sourceID == item.sourceID && $0.document == item.document } }),
              Set(plan.items.map(\.id)).count == plan.items.count else { throw MacLibraryRestoreError.changed }
        guard !plan.items.isEmpty else { return 0 }
        let root = try root(), manager = FileManager.default
        let journals = root.appendingPathComponent(".restore-journals", isDirectory: true)
        let commits = root.appendingPathComponent(".restore-committed", isDirectory: true)
        for folder in [root, journals, commits] { try MacRestoreDocument.ensureDirectory(folder) }
        let receipt = MacRestoreReceipt(id: plan.id, items: plan.items.map { .init(id: $0.id, sourceID: $0.sourceID) })
        let journal = journals.appendingPathComponent("\(plan.id.uuidString.lowercased()).json")
        let marker = commits.appendingPathComponent(journal.lastPathComponent)
        guard !manager.fileExists(atPath: journal.path), !manager.fileExists(atPath: marker.path) else {
            throw MacLibraryRestoreError.changed
        }
        for item in plan.items {
            let destination = try directory(for: item.id)
            guard !manager.fileExists(atPath: destination.path) else { throw MacLibraryRestoreError.changed }
        }
        // O recibo contém dados privados e precede qualquer pasta de destino.
        let receiptData = try LibraryBackupBuilder.encoder().encode(receipt)
        guard receiptData.count <= 64 * 1_024 * 1_024 else { throw MacLibraryRestoreError.unsupported }
        try receiptData.write(to: journal, options: .withoutOverwriting)
        var owned: [URL] = []
        do {
            for item in plan.items {
                try Task.checkCancellation()
                let destination = try directory(for: item.id)
                try manager.createDirectory(at: destination, withIntermediateDirectories: false,
                    attributes: [.posixPermissions: 0o700])
                owned.append(destination)
                try Data(plan.id.uuidString.utf8).write(to: destination.appendingPathComponent("restore-batch.txt"), options: .withoutOverwriting)
                let source = plan.stage.directory.appendingPathComponent("recordings/\(item.sourceID.uuidString.lowercased())")
                let prefix = "recordings/\(item.sourceID.uuidString.lowercased())/"
                for file in plan.stage.files where file.path.hasPrefix(prefix) {
                    let name = String(file.path.dropFirst(prefix.count))
                    guard ["audio.m4a", "meeting.json", "notes.txt", "transcripts.txt"].contains(name) || name.hasPrefix("parts/") || LibraryBackupOriginals.valid(name) else {
                        throw MacLibraryRestoreError.unsupported
                    }
                    if name == "audio.m4a" || name.hasPrefix("parts/") || LibraryBackupOriginals.valid(name) {
                        let target = destination.appendingPathComponent(name)
                        try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try MacRestoreDocument.copy(source.appendingPathComponent(name), to: target, receipt: file)
                    }
                }
                try MacRestoreDocument.validateAudio(destination.appendingPathComponent("audio.m4a"), duration: item.document.duration)
                let document = MacRestoreDocument.remap(item.document, to: item.id)
                let envelope = MacRestoreDocument.envelope(document, item: item)
                try LibraryBackupBuilder.encoder().encode(document).write(to: destination.appendingPathComponent("restored-backup.json"), options: .withoutOverwriting)
                try JSONEncoder.prometheusCloudEncoder.encode(envelope).write(to: destination.appendingPathComponent("recording.json"), options: .withoutOverwriting)
            }
            try Task.checkCancellation()
            try beforePublish()
            // Único ponto de publicação. Sem await nem cancelamento posterior:
            // falhar após este ponto nunca remove uma reunião já visível.
            try JSONEncoder().encode(plan.items.map(\.id)).write(to: marker, options: .atomic)
            return plan.items.count
        } catch {
            // Publicação ambígua: preservar, nunca apagar uma reunião visível.
            if manager.fileExists(atPath: marker.path) { throw error }
            for folder in owned { try? RecordingDeletionFiles.remove(folder, beneath: root) }
            if owned.allSatisfy({ !manager.fileExists(atPath: $0.path) }) { try? manager.removeItem(at: journal) }
            throw error
        }
    }

    private func restoreReceipts() throws -> [MacRestoreReceipt] {
        let folder = try root().appendingPathComponent(".restore-journals")
        guard FileManager.default.fileExists(atPath: folder.path) else { return [] }
        try MacRestoreDocument.checkDirectory(folder)
        return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).map { url in
            guard UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil,
                  try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]).isRegularFile == true,
                  try url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true,
                  (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? .max) <= 64 * 1_024 * 1_024 else { throw MacLibraryRestoreError.recovery }
            let value = try JSONDecoder.prometheusCloudDecoder.decode(MacRestoreReceipt.self, from: Data(contentsOf: url))
            guard value.schemaVersion == 1, value.id == UUID(uuidString: url.deletingPathExtension().lastPathComponent),
                  value.items.count <= 20, Set(value.items.map(\.id)).count == value.items.count else { throw MacLibraryRestoreError.recovery }
            return value
        }
    }

    private func recoverRestore() throws {
        let root = try root(), manager = FileManager.default
        if manager.fileExists(atPath: root.path) { try MacRestoreDocument.checkDirectory(root) }
        for receipt in try restoreReceipts() {
            let name = "\(receipt.id.uuidString.lowercased()).json"
            let marker = root.appendingPathComponent(".restore-committed/\(name)")
            if manager.fileExists(atPath: marker.path) {
                guard try JSONDecoder().decode([UUID].self, from: Data(contentsOf: marker)) == receipt.items.map(\.id) else {
                    throw MacLibraryRestoreError.recovery
                }
                continue
            }
            for item in receipt.items {
                let folder = try directory(for: item.id)
                if manager.fileExists(atPath: folder.path) {
                    guard try String(contentsOf: folder.appendingPathComponent("restore-batch.txt"), encoding: .utf8) == receipt.id.uuidString else {
                        throw MacLibraryRestoreError.recovery
                    }
                    try RecordingDeletionFiles.remove(folder, beneath: root)
                }
            }
            try manager.removeItem(at: root.appendingPathComponent(".restore-journals/\(name)"))
        }
    }
}

private nonisolated struct MacRestoreReceipt: Codable {
    struct Item: Codable {
        let id: UUID
        let sourceID: UUID
    }
    var schemaVersion = 1
    let id: UUID
    // Sem transcrições/títulos: excluir a reunião não deixa seu conteúdo
    // retido indevidamente em um diário operacional de recuperação.
    let items: [Item]
}

nonisolated enum MacRestoreDocument {
    static func retainingHistory(_ current: LibraryBackupDocument, directory: URL) throws -> LibraryBackupDocument {
        let url = directory.appendingPathComponent("restored-backup.json")
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true, (values.fileSize ?? .max) <= 16 * 1_024 * 1_024 else {
            throw LibraryBackupError.unsafeFile
        }
        let archived = try JSONDecoder.prometheusCloudDecoder.decode(LibraryBackupDocument.self, from: Data(contentsOf: url))
        guard archived.recordingID == current.recordingID else { throw LibraryBackupError.invalid }
        func merged<T>(_ original: [T], _ updated: [T], id: (T) -> UUID) -> [T] {
            let ids = Set(updated.map(id)); return original.filter { !ids.contains(id($0)) } + updated
        }
        return .init(recordingID: current.recordingID, title: current.title, createdAt: current.createdAt,
            startedAt: current.startedAt, endedAt: current.endedAt, duration: current.duration,
            timeZoneIdentifier: current.timeZoneIdentifier, notes: current.notes,
            transcripts: merged(archived.transcripts, current.transcripts, id: { $0.id }),
            speakers: merged(archived.speakers, current.speakers, id: { $0.id }),
            analyses: merged(archived.analyses, current.analyses, id: { $0.value.id }),
            results: archived.results, selectedTranscriptID: current.selectedTranscriptID, macVersions: archived.macVersions,
            transcriptCompleteness: archived.transcriptCompleteness.merging(current.transcriptCompleteness) { _, new in new })
    }
    static func checkDirectory(_ url: URL) throws {
        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true,
              url.standardizedFileURL == url.resolvingSymlinksInPath().standardizedFileURL else { throw LibraryBackupError.unsafeFile }
    }
    static func ensureDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try checkDirectory(url)
    }
    static func copy(_ source: URL, to target: URL, receipt: PortableZipWriter.Receipt) throws {
        let values = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              source.standardizedFileURL == source.resolvingSymlinksInPath().standardizedFileURL else { throw LibraryBackupError.unsafeFile }
        try FileManager.default.copyItem(at: source, to: target)
        let handle = try FileHandle(forReadingFrom: target); defer { try? handle.close() }
        var hash = SHA256(), count: UInt64 = 0
        while let data = try handle.read(upToCount: 1_048_576), !data.isEmpty {
            try Task.checkCancellation(); hash.update(data: data); count += UInt64(data.count)
        }
        guard count == receipt.byteCount, hash.finalize().map({ String(format: "%02x", $0) }).joined() == receipt.sha256 else { throw LibraryBackupError.integrity }
    }
    static func validateAudio(_ url: URL, duration: TimeInterval) throws {
        let file = try AVAudioFile(forReading: url), rate = file.processingFormat.sampleRate
        guard rate.isFinite, (8_000...192_000).contains(rate), file.length > 0,
              (1...8).contains(file.processingFormat.channelCount),
              file.fileFormat.streamDescription.pointee.mFormatID == kAudioFormatMPEG4AAC,
              abs(Double(file.length) / rate - duration) <= 1,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 1_024) else { throw MacLibraryRestoreError.unsupported }
        try file.read(into: buffer, frameCount: AVAudioFrameCount(min(file.length, 1_024)))
        guard buffer.frameLength > 0 else { throw MacLibraryRestoreError.unsupported }
    }
    static func validate(_ doc: LibraryBackupDocument) throws {
        guard try LibraryBackupBuilder.encoder().encode(doc).count <= 16 * 1_024 * 1_024 else { throw MacLibraryRestoreError.unsupported }
        guard doc.isValid, doc.duration > 0, doc.duration <= 604_800,
              Set(doc.speakers.map(\.id)).count == doc.speakers.count,
              doc.transcripts.allSatisfy({ doc.transcriptCompleteness[$0.id.uuidString] != false }),
              doc.macVersions.allSatisfy({ $0.isValid(for: doc.recordingID, audio: $0.sourceAudio, transcriptID: $0.sourceTranscriptID) }) else { throw MacLibraryRestoreError.unsupported }
        for transcript in doc.transcripts + doc.macVersions.map(\.transcript) {
            var previous: Double = 0
            guard Set(transcript.segments.map(\.id)).count == transcript.segments.count else { throw MacLibraryRestoreError.unsupported }
            for segment in transcript.segments {
                guard segment.startTime.isFinite, segment.endTime.isFinite, segment.startTime >= previous,
                      segment.endTime >= segment.startTime, segment.endTime <= doc.duration + 2,
                      segment.confidence.map({ $0.isFinite && (0...1).contains($0) }) ?? true else { throw MacLibraryRestoreError.unsupported }
                previous = segment.startTime
            }
        }
        guard doc.analyses.allSatisfy({ value in
            guard let transcript = doc.transcripts.first(where: { $0.id == value.sourceTranscriptID }) else { return false }
            return value.value.isValid(for: transcript, duration: doc.duration)
        }) else { throw MacLibraryRestoreError.unsupported }
    }
    static func remap(_ doc: LibraryBackupDocument, to newID: UUID) -> LibraryBackupDocument {
        func id(_ old: UUID) -> UUID { CloudMacTranscription.contentID(Data("restore|\(newID)|\(old)".utf8)) }
        func transcript(_ value: CloudTranscript) -> CloudTranscript {
            .init(id: id(value.id), languageIdentifier: value.languageIdentifier, engine: value.engine, engineVersion: value.engineVersion,
                text: value.text, segments: value.segments.map { .init(id: id($0.id), startTime: $0.startTime, endTime: $0.endTime,
                    text: $0.text, speakerID: $0.speakerID.map(id), confidence: $0.confidence) })
        }
        func analysis(_ value: CloudMeetingAnalysis) -> CloudMeetingAnalysis {
            .init(id: id(value.id), summary: value.summary, items: value.items.map { .init(id: id($0.id), kind: $0.kind,
                text: $0.text, sourceTimestamp: $0.sourceTimestamp, assignee: $0.assignee, dueDate: $0.dueDate, organizer: $0.organizer) })
        }
        func speakers(_ values: [CloudSpeaker]) -> [CloudSpeaker] {
            values.map { .init(id: id($0.id), displayName: $0.displayName, localLabel: $0.localLabel, manuallyAdjusted: $0.manuallyAdjusted) }
        }
        return .init(recordingID: newID, title: doc.title, createdAt: doc.createdAt, startedAt: doc.startedAt, endedAt: doc.endedAt,
            duration: doc.duration, timeZoneIdentifier: doc.timeZoneIdentifier, notes: doc.notes, transcripts: doc.transcripts.map(transcript),
            speakers: speakers(doc.speakers), analyses: doc.analyses.map { .init(sourceTranscriptID: $0.sourceTranscriptID.map(id),
                createdAt: $0.createdAt, engineVersion: $0.engineVersion, value: analysis($0.value)) },
            results: doc.results.map { .init(id: id($0.id), createdAt: $0.createdAt, kind: $0.kind,
                sourceTranscriptID: $0.sourceTranscriptID.map(id), transcript: $0.transcript, summary: $0.summary, profile: $0.profile) },
            selectedTranscriptID: doc.selectedTranscriptID.map(id), macVersions: doc.macVersions.map {
                .init(schemaVersion: $0.schemaVersion, recordingID: newID, sourceTranscriptID: $0.sourceTranscriptID.map(id),
                    sourceAudio: $0.sourceAudio, createdAt: $0.createdAt, transcript: transcript($0.transcript),
                    analysis: $0.analysis.map(analysis), speakers: $0.speakers.map(speakers))
            }, transcriptCompleteness: Dictionary(uniqueKeysWithValues: doc.transcriptCompleteness.compactMap { key, value in
                UUID(uuidString: key).map { (id($0).uuidString, value) }
            }))
    }
    static func envelope(_ doc: LibraryBackupDocument, item: MacLibraryRestorePlan.Item) -> CloudRecordingEnvelope {
        let version = doc.macVersions.first(where: { $0.id == doc.selectedTranscriptID })
            ?? (doc.transcripts.isEmpty ? doc.macVersions.last : nil)
        let selected = version?.transcript ?? doc.transcripts.first(where: { $0.id == doc.selectedTranscriptID }) ?? doc.transcripts.last
        let analysis = version?.analysis ?? doc.analyses.last(where: { $0.sourceTranscriptID == selected?.id })?.value
        let audio = CloudAudioDescriptor(format: "m4a", totalBytes: Int64(item.byteCount), duration: doc.duration,
            checksum: item.checksum, artifacts: [.init(remoteName: "audio.m4a", checksum: item.checksum, byteCount: Int64(item.byteCount))])
        var envelope = CloudRecordingEnvelope(schemaVersion: CloudRecordingEnvelope.currentSchemaVersion,
            recordingID: doc.recordingID, title: doc.title, createdAt: doc.createdAt, startedAt: doc.startedAt, endedAt: doc.endedAt,
            duration: doc.duration, state: "restored", notes: doc.notes, languageIdentifier: selected?.languageIdentifier ?? "pt-BR",
            captureSessionID: doc.recordingID, audio: audio, transcript: selected, speakers: version?.speakers ?? doc.speakers, analysis: analysis)
        envelope.analysisSourceTranscriptID = analysis == nil ? nil : selected?.id
        envelope.originDevice = "mac"; envelope.timeZoneIdentifier = doc.timeZoneIdentifier
        // Nenhum pedido automático é criado ao recuperar uma cópia.
        return envelope
    }
}
