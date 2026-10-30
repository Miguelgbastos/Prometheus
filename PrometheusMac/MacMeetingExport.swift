import AppKit
import Foundation
import UniformTypeIdentifiers

/// Cria uma cópia escolhida explicitamente pela pessoa no Mac. Nenhum arquivo
/// temporário é enviado ao iCloud, e o conteúdo original da reunião não muda.
@MainActor
enum MacMeetingExport {
    enum Format: CaseIterable {
        case plainText
        case markdown
        case json

        var title: String {
            switch self {
            case .plainText: "Transcrição (.txt)"
            case .markdown: "Reunião completa (.md)"
            case .json: "Dados estruturados (.json)"
            }
        }

        var fileExtension: String {
            switch self {
            case .plainText: "txt"
            case .markdown: "md"
            case .json: "json"
            }
        }

        var contentType: UTType {
            switch self {
            case .plainText: .plainText
            case .markdown: UTType(filenameExtension: "md") ?? .plainText
            case .json: .json
            }
        }
    }

    static func save(
        envelope: CloudRecordingEnvelope,
        refinement: CloudMacRefinement?,
        format: Format,
        localVersion: MacTranscriptionCheckpoint? = nil,
        readingVersion: MacReadingVersion? = nil
    ) throws -> URL? {
        let panel = NSSavePanel()
        panel.title = "Exportar cópia da reunião"
        panel.message = "A cópia será salva apenas no local escolhido. Áudio não é incluído."
        panel.nameFieldStringValue = "\(safeFileName(envelope.title)).\(format.fileExtension)"
        panel.allowedContentTypes = [format.contentType]
        panel.canCreateDirectories = true

        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        guard let data = content(envelope: envelope, refinement: refinement, format: format, localVersion: localVersion, readingVersion: readingVersion).data(using: .utf8) else {
            throw CocoaError(.fileWriteInapplicableStringEncoding)
        }
        try data.write(to: url, options: .atomic)
        return url
    }

    static func saveLocalTranscript(_ transcript: CloudTranscript, title: String) throws -> URL? {
        let panel = NSSavePanel()
        panel.title = "Exportar transcrição do Mac"
        panel.nameFieldStringValue = "\(safeFileName(title))-Mac.txt"
        panel.allowedContentTypes = [.plainText]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        try (transcript.text + "\n").write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    static func content(
        envelope: CloudRecordingEnvelope,
        refinement: CloudMacRefinement?,
        format: Format,
        localVersion: MacTranscriptionCheckpoint?,
        readingVersion: MacReadingVersion? = nil
    ) -> String {
        let selected = readingVersion.flatMap { candidate in
            MacReadingPolicy.versions(envelope: envelope, checkpoint: localVersion, refinement: refinement)
                .first { $0.selection == candidate.selection }
        }
        switch format {
        case .plainText:
            let local = localVersion.flatMap { $0.isComplete && $0.matches(envelope) ? $0.transcript : nil }
            let transcript = (selected?.transcript ?? envelope.transcript ?? local)?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return transcript.isEmpty
                ? "Nenhuma transcrição disponível para esta reunião.\n"
                : transcript + "\n"
        case .markdown:
            let main = selected.map { value in
                "## Versão principal: \(value.title)\n\n\(value.analysis?.summary ?? "")\n\n\(value.transcript.text)\n\n"
            } ?? ""
            return main + markdown(envelope: envelope, refinement: refinement, localVersion: localVersion)
        case .json:
            let local = localVersion.flatMap { $0.isComplete && $0.matches(envelope) ? $0 : nil }
            let validRefinement = refinement.flatMap { value in
                envelope.transcript.flatMap {
                    value.isValid(for: envelope.id, transcript: $0, duration: envelope.duration) ? value.analysis : nil
                }
            }
            let document = MacExportDocument(schemaVersion: 1, recordingID: envelope.id, title: envelope.title,
                createdAt: envelope.createdAt, duration: envelope.duration, notes: envelope.notes,
                phoneTranscript: envelope.transcript, speakers: envelope.speakers,
                phoneAnalysis: envelope.analysisForCurrentTranscript, macTranscript: local?.transcript,
                macAnalysis: local?.analysis.flatMap { analysis in
                    local.flatMap { analysis.isValid(for: $0.transcript, duration: envelope.duration) ? analysis : nil }
                }, refinedAnalysis: validRefinement, selectedSource: selected?.id.rawValue,
                selectedTranscript: selected?.transcript, selectedAnalysis: selected?.analysis)
            guard let data = try? JSONEncoder.prometheusCloudEncoder.encode(document),
                  let text = String(data: data, encoding: .utf8) else { return "{}\n" }
            return text + "\n"
        }
    }

    static func saveOriginalAudio(_ source: URL, title: String) throws -> URL? {
        let panel = NSSavePanel()
        panel.title = "Exportar cópia do áudio original"
        panel.nameFieldStringValue = "\(safeFileName(title)).m4a"
        panel.allowedContentTypes = [UTType(filenameExtension: "m4a") ?? .audio]
        guard panel.runModal() == .OK, let destination = panel.url else { return nil }
        try copyOriginalAudio(source, to: destination)
        return destination
    }

    static func copyOriginalAudio(_ source: URL, to destination: URL) throws {
        guard source.resolvingSymlinksInPath().standardizedFileURL != destination.resolvingSymlinksInPath().standardizedFileURL else {
            throw CocoaError(.fileWriteFileExists)
        }
        // Sem transcodificação, substituição ou alteração do original. Um
        // destino existente resulta em erro, nunca sobrescrita silenciosa.
        try FileManager.default.copyItem(at: source, to: destination)
    }

    private static func markdown(envelope: CloudRecordingEnvelope, refinement: CloudMacRefinement?,
                                 localVersion: MacTranscriptionCheckpoint?) -> String {
        var sections = ["# \(envelope.title)", ""]
        sections.append("- Data: \(envelope.createdAt.formatted(date: .long, time: .shortened))")
        sections.append("- Duração: \(formattedDuration(envelope.duration))")
        if let locale = envelope.languageIdentifier ?? envelope.transcript?.languageIdentifier {
            sections.append("- Idioma: \(locale)")
        }

        append(analysis: envelope.analysisForCurrentTranscript, heading: "Resultado do iPhone", to: &sections)
        if let refinement, let transcript = envelope.transcript,
           refinement.isValid(for: envelope.recordingID, transcript: transcript, duration: envelope.duration) {
            append(analysis: refinement.analysis, heading: "Resultado refinado no Mac", to: &sections)
        }
        if let localVersion, localVersion.isComplete, localVersion.matches(envelope) {
            append(analysis: localVersion.analysis, heading: "Resultado da transcrição do Mac", to: &sections)
            sections += ["", "## Transcrição do Mac", ""]
            sections += localVersion.transcript.segments.map { "[\(formattedDuration($0.startTime))] \($0.text)" }
        }

        if !envelope.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            sections += ["", "## Notas", "", envelope.notes]
        }

        if let transcript = envelope.transcript {
            sections += ["", "## Transcrição"]
            if transcript.segments.isEmpty {
                sections += ["", transcript.text]
            } else {
                let names = Dictionary(uniqueKeysWithValues: (envelope.speakers ?? []).map { ($0.id, $0.displayName) })
                for segment in transcript.segments {
                    let speaker = segment.speakerID.flatMap { names[$0] }.map { "\($0): " } ?? ""
                    sections.append("[\(formattedDuration(segment.startTime))] \(speaker)\(segment.text)")
                }
            }
        }

        return sections.joined(separator: "\n") + "\n"
    }

    private static func append(analysis: CloudMeetingAnalysis?, heading: String, to sections: inout [String]) {
        guard let analysis else { return }
        if !analysis.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            sections += ["", "## \(heading)", "", analysis.summary]
        }
        guard !analysis.items.isEmpty else { return }
        sections += ["", "### Itens"]
        for item in analysis.items {
            let timestamp = item.sourceTimestamp.map { " (\(formattedDuration($0)))" } ?? ""
            let assignee = item.assignee.map { " — Responsável: \($0)" } ?? ""
            sections.append("- **\(item.kind)**\(timestamp): \(item.text)\(assignee)")
        }
    }

    private static func safeFileName(_ title: String) -> String {
        let cleaned = title
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Prometheus" : String(cleaned.prefix(100))
    }
}

private struct MacExportDocument: Encodable {
    let schemaVersion: Int
    let recordingID: UUID
    let title: String
    let createdAt: Date
    let duration: TimeInterval
    let notes: String
    let phoneTranscript: CloudTranscript?
    let speakers: [CloudSpeaker]?
    let phoneAnalysis: CloudMeetingAnalysis?
    let macTranscript: CloudTranscript?
    let macAnalysis: CloudMeetingAnalysis?
    let refinedAnalysis: CloudMeetingAnalysis?
    let selectedSource: String?
    let selectedTranscript: CloudTranscript?
    let selectedAnalysis: CloudMeetingAnalysis?
}
