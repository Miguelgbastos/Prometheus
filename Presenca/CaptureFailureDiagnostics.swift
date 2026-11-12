import Foundation

/// Histórico técnico local e limitado. Não inclui voz, texto, caminhos,
/// mensagens de erro (que podem conter conteúdo da reunião) nem credenciais.
@MainActor
enum CaptureFailureDiagnostics {
    enum Stage: String, Codable {
        case finalization, libraryLookup, librarySave, recoveryRead, recoveryMissingAudio, recoveryPreparation
    }

    struct Entry: Codable, Equatable {
        let date: Date
        let stage: Stage
        let sessionID: UUID?
        let build: String
        let domain: String
        let code: Int
    }

    static func record(_ stage: Stage, sessionID: UUID? = nil, error: Error,
                       destination: URL? = defaultDestination) {
        guard let destination else { return }
        do {
            var entries: [Entry] = []
            if FileManager.default.fileExists(atPath: destination.path) {
                // Um histórico inválido/grande permanece como evidência, sem
                // impedir salvar áudio nem ser silenciosamente sobrescrito.
                let size = try destination.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size <= 64 * 1_024 else { return }
                entries = try JSONDecoder().decode([Entry].self, from: Data(contentsOf: destination))
            }
            let nsError = error as NSError
            let allowedDomains = [NSCocoaErrorDomain, NSOSStatusErrorDomain, NSURLErrorDomain,
                                  "AVFoundationErrorDomain", "NSSQLiteErrorDomain"]
            let domain = allowedDomains.contains(nsError.domain) ? nsError.domain : "ApplicationError"
            entries = Array(entries.suffix(63))
            let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "unknown"
            entries.append(Entry(date: .now, stage: stage, sessionID: sessionID, build: build, domain: domain, code: nsError.code))
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try JSONEncoder().encode(entries).write(to: destination, options: .atomic)
        } catch {
            // Diagnóstico é auxiliar: uma falha aqui nunca invalida a captura.
        }
    }

    private static var defaultDestination: URL? {
        (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                     appropriateFor: nil, create: true))?
            .appendingPathComponent("CaptureDiagnostics", isDirectory: true)
            .appendingPathComponent("failures.json")
    }
}
