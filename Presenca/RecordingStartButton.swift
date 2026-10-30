import SwiftUI

/// Controle de captura, distinto de um botão circular de reprodução.
/// A borda mantém o alvo visível também sobre fundos claros e escuros.
struct RecordingStartButton: View {
    var label = "Iniciar gravação"
    var busy = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Circle()
                .fill(.red)
                .padding(4)
                .overlay { Circle().strokeBorder(.secondary.opacity(0.35), lineWidth: 1) }
                .frame(width: 60, height: 60)
                .contentShape(.circle)
                .overlay {
                    if busy { ProgressView().tint(.white) }
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .disabled(busy)
    }
}
