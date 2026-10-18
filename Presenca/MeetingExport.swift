import Foundation

/// Formatos locais que o usuário pode compartilhar sob demanda. Criar um
/// arquivo de exportação nunca altera a gravação original nem o banco local.
nonisolated enum MeetingExportFormat: String, CaseIterable, Identifiable, Sendable {
    case originalAudio
    case plainText
    case markdown
    case json

    var id: String { rawValue }

    var title: String {
        switch self {
        case .originalAudio: "Áudio original (.m4a)"
        case .plainText: "Transcrição (.txt)"
        case .markdown: "Reunião completa (.md)"
        case .json: "Dados estruturados (.json)"
        }
    }

    var fileExtension: String {
        switch self {
        case .originalAudio: "m4a"
        case .plainText: "txt"
        case .markdown: "md"
        case .json: "json"
        }
    }
}

nonisolated enum MeetingExportError: LocalizedError {
    case originalAudioUnavailable

    var errorDescription: String? {
        switch self {
        case .originalAudioUnavailable:
            "O arquivo de áudio original não está disponível neste iPhone."
        }
    }
}

/// Governança das cópias criadas para o share sheet. Esses arquivos não são a
/// biblioteca do usuário: são cópias temporárias, isoladas em um diretório
/// conhecido e removidas depois do período de retenção. Nunca percorremos nem
/// removemos arquivos fora de `MeetingExports`.
nonisolated enum MeetingExportMaintenance {
    static let directoryName = "MeetingExports"
    static let retentionInterval: TimeInterval = 24 * 60 * 60

    static func defaultExportsRoot() throws -> URL {
        let root = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        return root.appendingPathComponent(directoryName, isDirectory: true)
    }

    /// Remove somente diretórios de uma reunião que já expiraram. Falhas de
    /// I/O são deliberadamente locais: uma exportação antiga jamais impede a
    /// criação de uma nova cópia, e a próxima abertura tenta limpar de novo.
    @discardableResult
    static func cleanupExpiredCopies(
        in exportsRoot: URL,
        now: Date = .now
    ) -> Int {
        guard exportsRoot.lastPathComponent == directoryName,
              let entries = try? FileManager.default.contentsOfDirectory(
                at: exportsRoot,
                includingPropertiesForKeys: [
                    .isDirectoryKey,
                    .contentModificationDateKey,
                    .creationDateKey
                ],
                options: [.skipsHiddenFiles]
              ) else {
            return 0
        }

        var removed = 0
        for entry in entries {
            guard let values = try? entry.resourceValues(forKeys: [
                .isDirectoryKey,
                .contentModificationDateKey,
                .creationDateKey
            ]),
            values.isDirectory == true,
            let lastModified = values.contentModificationDate ?? values.creationDate,
            now.timeIntervalSince(lastModified) >= retentionInterval else {
                continue
            }

            if (try? FileManager.default.removeItem(at: entry)) != nil {
                removed += 1
            }
        }
        return removed
    }

    static func storageUsage(in exportsRoot: URL) -> Int64 {
        guard exportsRoot.lastPathComponent == directoryName,
              let enumerator = FileManager.default.enumerator(
                at: exportsRoot,
                includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
                options: [.skipsHiddenFiles]
              ) else {
            return 0
        }

        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                  values.isRegularFile == true else {
                continue
            }
            total += Int64(values.fileSize ?? 0)
        }
        return total
    }
}

/// Valor imutável e enviável ao gerador de arquivos. Ele impede que o
/// trabalho de I/O precise tocar nos modelos SwiftData diretamente.
nonisolated struct MeetingExportSnapshot: Sendable, Codable {
    nonisolated struct TranscriptSegment: Sendable, Codable {
        let startTime: TimeInterval
        let endTime: TimeInterval
        let text: String
        let speaker: String?
    }

    nonisolated struct AnalysisItem: Sendable, Codable {
        let kind: String
        let text: String
        let sourceTimestamp: TimeInterval?
        let assignee: String?
        let dueDate: Date?
    }

    let recordingID: UUID
    let title: String
    let createdAt: Date
    let duration: TimeInterval
    let originalAudioURL: URL
    let transcriptLanguageIdentifier: String?
    let transcript: String?
    let transcriptSegments: [TranscriptSegment]
    let notes: String
    let summary: String?
    let analysisItems: [AnalysisItem]

    @MainActor
    static func make(from recording: Recording) -> MeetingExportSnapshot {
        let transcript = recording.transcripts.max { $0.createdAt < $1.createdAt }
        let speakers = Dictionary(uniqueKeysWithValues: recording.speakers.map { speaker in
            (speaker.id, speaker.displayName.isEmpty ? speaker.localLabel : speaker.displayName)
        })
        let segments = (transcript?.segments ?? [])
            .sorted { $0.startTime < $1.startTime }
            .map {
                TranscriptSegment(
                    startTime: $0.startTime,
                    endTime: $0.endTime,
                    text: $0.text,
                    speaker: $0.speakerID.flatMap { speakers[$0] }
                )
            }
        // Um resumo só é exportável com a mesma versão da transcrição que
        // acompanha o arquivo. Isso impede que um reprocessamento deixe uma
        // análise antiga parecendo evidência do texto atual.
        let analysis = transcript.flatMap { transcript in
            recording.analyses
                .filter { $0.sourceTranscriptID == transcript.id }
                .max { $0.createdAt < $1.createdAt }
        }
        let items = (analysis?.items ?? []).map {
            AnalysisItem(
                kind: $0.kind.title,
                text: $0.text,
                sourceTimestamp: $0.sourceTimestamp,
                assignee: $0.assignee,
                dueDate: $0.dueDate
            )
        }
        return MeetingExportSnapshot(
            recordingID: recording.id,
            title: recording.title,
            createdAt: recording.createdAt,
            duration: recording.duration,
            originalAudioURL: recording.originalAudioURL,
            transcriptLanguageIdentifier: transcript?.languageIdentifier,
            transcript: transcript?.text,
            transcriptSegments: segments,
            notes: recording.notes,
            summary: analysis?.summary,
            analysisItems: items
        )
    }
}

/// Escreve cópias de exportação em um diretório exclusivo do app. Nenhum
/// conteúdo sai do aparelho até que o usuário escolha um destino no share sheet.
actor MeetingExportBuilder {
    private let fileManager = FileManager.default
    private let exportsRootOverride: URL?

    init(exportsRoot: URL? = nil) {
        self.exportsRootOverride = exportsRoot
    }

    func export(_ snapshot: MeetingExportSnapshot, as format: MeetingExportFormat) throws -> URL {
        let directory = try exportDirectory(for: snapshot)
        let destination = nextAvailableDestination(
            in: directory,
            baseName: fileNameBase(for: snapshot),
            fileExtension: format.fileExtension
        )

        switch format {
        case .originalAudio:
            guard fileManager.fileExists(atPath: snapshot.originalAudioURL.path) else {
                throw MeetingExportError.originalAudioUnavailable
            }
            try fileManager.copyItem(at: snapshot.originalAudioURL, to: destination)
        case .plainText:
            try Self.plainText(for: snapshot).write(to: destination, atomically: true, encoding: .utf8)
        case .markdown:
            try Self.markdown(for: snapshot).write(to: destination, atomically: true, encoding: .utf8)
        case .json:
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            try encoder.encode(snapshot).write(to: destination, options: .atomic)
        }

        return destination
    }

    nonisolated static func plainText(for snapshot: MeetingExportSnapshot) -> String {
        let body = snapshot.transcript?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let body, !body.isEmpty else { return "Nenhuma transcrição disponível para esta reunião.\n" }
        return body + "\n"
    }

    nonisolated static func markdown(for snapshot: MeetingExportSnapshot) -> String {
        var sections = ["# \(snapshot.title)", ""]
        sections.append("- Data: \(snapshot.createdAt.formatted(date: .long, time: .shortened))")
        sections.append("- Duração: \(timeString(snapshot.duration))")
        if let language = snapshot.transcriptLanguageIdentifier {
            sections.append("- Idioma da transcrição: \(language)")
        }

        if let summary = snapshot.summary?.trimmingCharacters(in: .whitespacesAndNewlines), !summary.isEmpty {
            sections += ["", "## Resumo", "", summary]
        }

        if !snapshot.analysisItems.isEmpty {
            sections += ["", "## Anotações"]
            for item in snapshot.analysisItems {
                let timestamp = item.sourceTimestamp.map { " (\(timeString($0)))" } ?? ""
                var line = "- **\(item.kind)**\(timestamp): \(item.text)"
                if let assignee = item.assignee, !assignee.isEmpty { line += " — Responsável: \(assignee)" }
                if let dueDate = item.dueDate { line += " — Prazo: \(dueDate.formatted(date: .abbreviated, time: .omitted))" }
                sections.append(line)
            }
        }

        if !snapshot.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            sections += ["", "## Notas", "", snapshot.notes]
        }

        let segments = snapshot.transcriptSegments
        let transcript = snapshot.transcript?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !segments.isEmpty {
            sections += ["", "## Transcrição"]
            for segment in segments {
                let speaker = segment.speaker.map { "\($0): " } ?? ""
                sections.append("[\(timeString(segment.startTime))] \(speaker)\(segment.text)")
            }
        } else if !transcript.isEmpty {
            sections += ["", "## Transcrição", "", transcript]
        }

        return sections.joined(separator: "\n") + "\n"
    }

    private func exportDirectory(for snapshot: MeetingExportSnapshot) throws -> URL {
        let root = try exportsRootOverride ?? MeetingExportMaintenance.defaultExportsRoot()
        _ = MeetingExportMaintenance.cleanupExpiredCopies(in: root)
        let directory = root
            .appendingPathComponent(snapshot.recordingID.uuidString, isDirectory: true)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func nextAvailableDestination(
        in directory: URL,
        baseName: String,
        fileExtension: String
    ) -> URL {
        var ordinal = 1
        while true {
            let suffix = ordinal == 1 ? "" : "-\(ordinal)"
            let candidate = directory
                .appendingPathComponent(baseName + suffix)
                .appendingPathExtension(fileExtension)
            if !fileManager.fileExists(atPath: candidate.path) {
                return candidate
            }
            ordinal += 1
        }
    }

    private func fileNameBase(for snapshot: MeetingExportSnapshot) -> String {
        let folded = snapshot.title.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        let scalars = folded.unicodeScalars.map { scalar -> Character in
            CharacterSet.alphanumerics.contains(scalar) ? Character(String(scalar)) : "-"
        }
        let sanitized = String(scalars).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let deduplicated = sanitized.replacingOccurrences(of: "--", with: "-")
        return deduplicated.isEmpty ? "reuniao" : String(deduplicated.prefix(80))
    }
}
