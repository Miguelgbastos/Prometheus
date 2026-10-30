import AppKit
import SwiftUI

@MainActor enum MacAutomaticStatusLayoutChecks {
    static func run() throws {
        _ = NSApplication.shared
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("build/processing-status-2026-10-22", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let cases: [MacAutomaticFeedback] = [
            .init(step: .summary, detail: "Gerando resumo e sugestões neste Mac. Nenhum compromisso é criado automaticamente.", running: true),
            .init(step: .speakers, detail: "Identificando grupos de voz; nomes e correções manuais são preservados.", running: true),
            .init(step: .waiting, detail: "Conecte este Mac à alimentação externa e a uma rede Wi‑Fi para retomar.", running: false),
            .init(step: .retry, detail: "A etapa não foi concluída. Áudio, transcrição e resumo já salvo foram preservados. Tente novamente quando os recursos estiverem disponíveis.", running: false, retryAt: .now.addingTimeInterval(300))
        ]
        for (index, status) in cases.enumerated() {
            for scheme in [ColorScheme.light, .dark] {
                for width in [360.0, 600.0] {
                    let content = MacAutomaticStatusContent(status: status, canRetry: true, retry: {
                        preconditionFailure("Renderizar não pode iniciar processamento")
                    }).padding(24).frame(width: width, alignment: .leading)
                        .background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, scheme)
                    let host = NSHostingView(rootView: content)
                    let size = host.fittingSize
                    precondition(size.width.isFinite && size.height.isFinite && size.height > 0)
                    precondition(size.width <= width + 1)
                    host.frame = CGRect(origin: .zero, size: size)
                    host.layoutSubtreeIfNeeded()
                    guard let image = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { preconditionFailure("Sem captura nativa") }
                    host.cacheDisplay(in: host.bounds, to: image)
                    guard let bytes = image.representation(using: .png, properties: [:]) else { preconditionFailure("Sem PNG") }
                    try bytes.write(to: root.appendingPathComponent("status-\(index)-\(scheme)-\(Int(width)).png"), options: .atomic)
                }
            }
        }
        print("PASS: 16 renders nativos de status Mac, claro/escuro e duas larguras; nenhum processamento iniciado.")
    }
}
