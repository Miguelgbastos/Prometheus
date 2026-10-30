import Foundation

/// UUIDs confirmados por lápide, nunca diferença entre duas bibliotecas.
/// Remove somente diretórios/arquivos determinísticos do sandbox do app.
actor MacRecordingDeletionPurger {
    private let rootOverride: URL?
    init(root: URL? = nil) { rootOverride = root }
    func removeCopies(for ids: Set<UUID>) throws {
        let root = try rootOverride ?? FileManager.default.url(for: .applicationSupportDirectory,
            in: .userDomainMask, appropriateFor: nil, create: true).appendingPathComponent("Prometheus", isDirectory: true)
        for id in ids {
            let name = id.uuidString.lowercased()
            for path in ["Imported/\(name)", "Captures/\(name)", "Transcriptions/\(name).json", "TranscriptionArchives/\(name)", "TranscriptionDelivery/\(name).json"] {
                try RecordingDeletionFiles.remove(root.appendingPathComponent(path), beneath: root)
            }
        }
    }
}
