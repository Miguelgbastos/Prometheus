import SwiftUI

nonisolated enum MeetingVersionPresentation: Equatable {
    case choose(MeetingVersionTarget)
    case restore(UUID?)
    case failure(String)

    var title: String {
        switch self {
        case .choose: "Usar versão do Mac?"
        case .restore: "Voltar à versão do iPhone?"
        case .failure: "Não foi possível trocar a versão"
        }
    }
    var message: String {
        switch self {
        case .choose:
            "Leitura, resumo, sugestões e exportação neste iPhone usarão esta versão. O áudio e as duas versões serão preservados. Nenhuma tarefa ou evento será criado."
        case .restore:
            "Leitura, resumo, sugestões e exportação voltarão à versão do iPhone. A versão do Mac continuará em Resultados."
        case let .failure(message): message
        }
    }
}

/// Alerta Apple nativo. As ações recebem o valor renderizado, nunca relêem
/// o Binding que o sistema pode ter limpado ao dispensar a apresentação.
private struct MeetingVersionConfirmationModifier: ViewModifier {
    @Binding var presentation: MeetingVersionPresentation?
    let onChoose: (MeetingVersionTarget) -> Void
    let onRestore: (UUID?) -> Void

    func body(content: Content) -> some View {
        content.alert(presentation?.title ?? "Versão principal", isPresented: Binding(
            get: { presentation != nil }, set: { if !$0 { presentation = nil } }
        ), presenting: presentation) { value in
            switch value {
            case let .choose(target):
                Button("Cancelar", role: .cancel) { }
                Button("Usar versão do Mac") { onChoose(target) }
            case let .restore(choiceID):
                Button("Cancelar", role: .cancel) { }
                Button("Voltar ao iPhone") { onRestore(choiceID) }
            case .failure:
                Button("OK", role: .cancel) { }
            }
        } message: { Text($0.message) }
    }
}

extension View {
    func meetingVersionConfirmation(presentation: Binding<MeetingVersionPresentation?>,
                                    onChoose: @escaping (MeetingVersionTarget) -> Void,
                                    onRestore: @escaping (UUID?) -> Void) -> some View {
        modifier(MeetingVersionConfirmationModifier(presentation: presentation, onChoose: onChoose, onRestore: onRestore))
    }
}

struct MeetingVersionChoiceButton: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let action: () -> Void
    var body: some View {
        Button("Usar como principal neste iPhone", action: action)
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            // A cápsula pode cortar o início/fim de rótulos com várias linhas.
            .buttonBorderShape(dynamicTypeSize.isAccessibilitySize ? .roundedRectangle : .capsule)
            .accessibilityIdentifier("meeting.chooseMacVersion")
    }
}

struct MeetingVersionHeader: View {
    let isMac: Bool
    let disabled: Bool
    let onRestore: () -> Void
    var body: some View {
        Text(isMac ? "Principal neste iPhone: versão do Mac" : "A origem da versão escolhida mudou. A versão do iPhone está sendo exibida até uma nova revisão.")
            .font(.footnote).foregroundStyle(.secondary)
        Button("Voltar à versão do iPhone", action: onRestore)
            .disabled(disabled)
            .accessibilityIdentifier("meeting.restorePhoneVersion")
    }
}
