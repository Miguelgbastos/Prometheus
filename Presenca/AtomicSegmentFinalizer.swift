import Foundation

/// Promove um CAF fechado para o nome definitivo sem substituir segmentos
/// existentes. O arquivo temporário fica no mesmo diretório para que o rename
/// seja atômico no volume do app.
nonisolated enum AtomicSegmentFinalizer {
    static func finalize(temporaryURL: URL, destinationURL: URL) throws {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: temporaryURL.path) else {
            throw RecordingError.couldNotStart
        }
        guard !fileManager.fileExists(atPath: destinationURL.path) else {
            throw RecordingError.couldNotStart
        }

        let handle = try FileHandle(forWritingTo: temporaryURL)
        try handle.synchronize()
        try handle.close()
        try fileManager.moveItem(at: temporaryURL, to: destinationURL)
    }
}
