import SwiftUI

struct MeetingMetadataConflictView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let local: MeetingMetadataValues
    let state: MeetingMetadataState
    let resolve: @MainActor (MeetingMetadataField, Bool, UUID) async throws -> Void
    @State private var working = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Há edições diferentes no mesmo campo. Seu texto foi preservado; escolha qual versão manter.")
                .foregroundStyle(.secondary)
            ForEach(MeetingMetadataField.allCases) { field in
                if let conflict = state.conflicts[field.rawValue] {
                    Text(field.label).font(.headline)
                    DisclosureGroup("Comparar as duas versões") {
                        comparison("Neste aparelho", value: local[field])
                        comparison("Sincronizado", value: conflict.remoteValue)
                    }
                    ViewThatFits(in: .horizontal) {
                        HStack {
                            action("Manter deste aparelho", field: field, keepLocal: true, conflict: conflict)
                            action("Usar sincronizado", field: field, keepLocal: false, conflict: conflict)
                        }
                        VStack(alignment: .leading) {
                            action("Manter deste aparelho", field: field, keepLocal: true, conflict: conflict)
                            action("Usar sincronizado", field: field, keepLocal: false, conflict: conflict)
                        }
                    }
                }
            }
            if working { ProgressView("Salvando escolha…") }
            if let error { Text(error).font(.callout).foregroundStyle(.red) }
            Text("A escolha é salva localmente. Se o outro aparelho editar novamente, o app pedirá uma nova revisão. Áudio e resultados não são alterados.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func comparison(_ title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.subheadline.bold())
            ScrollView {
                Text(value.isEmpty ? "Sem notas" : value).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: 180)
        }.padding(.vertical, 6)
    }
    private func action(_ title: String, field: MeetingMetadataField, keepLocal: Bool, conflict: MeetingMetadataConflict) -> some View {
        Button(title) {
            working = true; error = nil
            Task {
                defer { working = false }
                do { try await resolve(field, keepLocal, conflict.remoteVersion) }
                catch { self.error = error.localizedDescription }
            }
        }.buttonStyle(.bordered).controlSize(.large)
            .buttonBorderShape(dynamicTypeSize.isAccessibilitySize ? .roundedRectangle : .automatic)
            .disabled(working)
    }
}
