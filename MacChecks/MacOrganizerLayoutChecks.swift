import AppKit
import Foundation
import SwiftUI

/// Renderiza a revisão de produção com estado sintético. Não inicializa o
/// app, a biblioteca, CloudKit, permissões ou um EKEventStore real.
@MainActor private final class LayoutOrganizerWriter: MacOrganizerWriting {
    private(set) var requests = 0
    private(set) var writes = 0

    func requestAccess(_ kind: MacOrganizerKind) async throws -> Bool {
        requests += 1
        preconditionFailure("Uma renderização não pode solicitar permissão.")
    }
    func lists() -> [MacReminderList] { [] }
    func write(_ drafts: [MacOrganizerDraft], kind: MacOrganizerKind, listID: String?) throws -> [String] {
        writes += 1
        preconditionFailure("Uma renderização não pode criar lembretes ou eventos.")
    }
}

@main struct MacOrganizerLayoutChecks {
    @MainActor static func main() throws {
        let app = NSApplication.shared
        _ = app.setActivationPolicy(.prohibited)
        precondition(app.activationPolicy() == .prohibited, "O processo de renderização não pode ativar uma interface de app.")
        let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("build/quality-review-2026-10-23/mac", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("prometheus-organizer-render-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let timestamp = ISO8601DateFormatter().date(from: "2026-10-24T18:00:00Z")!
        let requests: [MacOrganizerRequest] = [
            .init(recordingID: UUID(), analysisID: UUID(), kind: .reminders, drafts: [
                .init(id: UUID(), title: "Enviar a proposta revisada para avaliação", start: timestamp,
                    end: timestamp.addingTimeInterval(3_600), usesSuggestedDate: true,
                    timeZoneIdentifier: "America/Sao_Paulo", temporalEvidence: "amanhã",
                    usesSuggestedEnd: false,
                    evidenceQuote: "Ana ficou de enviar a proposta revisada amanhã para a avaliação da equipe.",
                    sourceTimestamp: 751, assignee: "Ana", includeDueDate: false)
            ]),
            .init(recordingID: UUID(), analysisID: UUID(), kind: .events, drafts: [
                .init(id: UUID(), title: "Reunião de revisão da proposta", start: timestamp,
                    end: timestamp.addingTimeInterval(3_600), usesSuggestedDate: false,
                    location: "sala azul", timeZoneIdentifier: "America/Sao_Paulo", temporalEvidence: "amanhã · às 15h",
                    usesSuggestedEnd: true,
                    evidenceQuote: "Combinamos a reunião amanhã às 15h na sala azul. O horário de término ainda não foi definido.",
                    sourceTimestamp: 1_126, assignee: nil)
            ])
        ]
        var count = 0
        for request in requests {
            for scheme in [ColorScheme.light, .dark] {
                for width in [600.0, 800.0] {
                    let writer = LayoutOrganizerWriter()
                    let service = MacOrganizerService(writer: writer, root: scratch.appendingPathComponent(UUID().uuidString))
                    precondition(service.error == nil)
                    let height = 840.0
                    let content = MacOrganizerComposer(request: request, sourceIsCurrent: { true }, service: service)
                        .environment(\.colorScheme, scheme)
                        .environment(\.locale, Locale(identifier: "pt_BR"))
                        .frame(width: width, height: height)
                        .background(Color(nsColor: .windowBackgroundColor))
                    let host = NSHostingView(rootView: content)
                    host.sizingOptions = []
                    let window = NSWindow(contentRect: CGRect(x: -20_000, y: -20_000, width: width, height: height),
                        styleMask: [.borderless], backing: .buffered, defer: false)
                    window.isReleasedWhenClosed = false
                    window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                    window.contentView = host
                    host.frame = CGRect(x: 0, y: 0, width: width, height: height)
                    host.layoutSubtreeIfNeeded()
                    // O run loop acomoda apenas nosso NSHostingView offscreen;
                    // não abre janela nem ativa uma instância do Prometheus.
                    RunLoop.current.run(until: Date().addingTimeInterval(0.15))
                    host.layoutSubtreeIfNeeded()
                    guard let image = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
                        preconditionFailure("Não foi possível capturar a revisão nativa.")
                    }
                    host.cacheDisplay(in: host.bounds, to: image)
                    guard let bytes = image.representation(using: .png, properties: [:]), bytes.count > 1_000 else {
                        preconditionFailure("A revisão não produziu um PNG válido.")
                    }
                    let name = "organizer-\(request.kind.rawValue)-\(scheme)-\(Int(width)).png"
                    try bytes.write(to: output.appendingPathComponent(name), options: .atomic)
                    precondition(writer.requests == 0 && writer.writes == 0 && service.receipts.isEmpty)
                    window.close()
                    count += 1
                }
            }
        }
        print("PASS: \(count) renders nativos da revisão Mac, claro/escuro em 600/800pt; nenhuma permissão, criação EventKit, biblioteca real ou instância do Prometheus foi aberta.")
        print(output.path)
    }
}
