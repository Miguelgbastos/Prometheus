import SwiftUI

struct MacAutomaticStatusContent: View {
    let status: MacAutomaticFeedback
    let canRetry: Bool
    let retry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                if status.running { ProgressView().controlSize(.small).accessibilityLabel("Etapa em execução") }
                Text(status.step.rawValue).font(.headline)
            }
            if !status.detail.isEmpty, status.detail != status.step.rawValue {
                Text(status.detail).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            }
            if let date = status.retryAt {
                Text("Nova verificação a partir de \(date.formatted(date: .omitted, time: .shortened)). Depende das condições do Mac e do iCloud.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if status.step == .retry {
                Button("Tentar novamente") { retry() }
                    .buttonStyle(.glass).disabled(!canRetry)
                    .help("Retomar as etapas pendentes sem apagar o progresso salvo ou gerar outro pedido")
                    .accessibilityIdentifier("mac.processing.retry")
            }
            if status.step == .waiting {
                SettingsLink { Text("Abrir Ajustes") }.buttonStyle(.glass)
            }
        }
        .accessibilityElement(children: .contain)
    }
}
