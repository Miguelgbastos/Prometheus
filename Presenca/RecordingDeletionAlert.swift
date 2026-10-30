import SwiftUI

/// Alerta do sistema, sem âncora de popover, offsets ou dimensões fixas.
/// A ação recebe o UUID do snapshot apresentado, antes de iniciar qualquer Task.
private struct RecordingDeletionAlertModifier: ViewModifier {
    @Binding var presentation: RecordingDeletionPresentation?
    let onConfirm: (UUID) -> Void

    func body(content: Content) -> some View {
        content.alert(presentation?.title ?? "", isPresented: Binding(
            get: { presentation != nil },
            set: { if !$0 { presentation = nil } }
        ), presenting: presentation) { captured in
            if case let .confirmation(target) = captured {
                Button("Cancelar", role: .cancel) {}
                Button("Excluir", role: .destructive) { onConfirm(target.id) }
            } else {
                Button("OK", role: .cancel) {}
            }
        } message: { Text($0.message) }
    }
}

extension View {
    func recordingDeletionAlert(presentation: Binding<RecordingDeletionPresentation?>,
                                onConfirm: @escaping (UUID) -> Void) -> some View {
        modifier(RecordingDeletionAlertModifier(presentation: presentation, onConfirm: onConfirm))
    }
}
