import SwiftUI

struct ProcessingStepStatusView: View {
    let progress: ProcessingStepProgress
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(progress.stage.rawValue).font(.headline)
            if let fraction = progress.fraction {
                PrometheusProgressBar(progress: fraction, accessibilityLabel: "Posição de áudio analisada nesta etapa")
            }
            if !detail.isEmpty, detail != progress.stage.rawValue {
                Text(detail).font(.footnote)
            }
            Text(progress.explanation).font(.caption).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .contain)
    }
}
