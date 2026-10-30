import SwiftUI

struct MacMeetingEditor: View {
    @Environment(\.dismiss) private var dismiss
    let recordingID: UUID
    let library: CloudLibraryViewModel
    @State var title: String
    @State var notes: String
    @State private var saving = false
    @State private var error: String?
    private let baseline: MacMeetingMetadata

    init(recordingID: UUID, library: CloudLibraryViewModel, title: String, notes: String) {
        self.recordingID = recordingID; self.library = library
        _title = State(initialValue: title); _notes = State(initialValue: notes)
        baseline = .init(title: title, notes: notes)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Editar reunião").font(.title2.bold())
            Form {
                TextField("Título", text: $title, axis: .vertical)
                Section("Notas") { TextEditor(text: $notes).frame(minHeight: 180) }
            }.formStyle(.grouped)
            Text("Título e notas são salvos neste Mac e sincronizados com o iPhone quando o iCloud estiver ativo. Edições concorrentes do mesmo campo pedem revisão; o áudio original não é alterado.")
                .foregroundStyle(.secondary)
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Button("Cancelar") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Salvar") {
                    saving = true
                    Task {
                        defer { saving = false }
                        do {
                            try await library.saveMetadata(.init(title: title.trimmingCharacters(in: .whitespacesAndNewlines), notes: notes), recordingID: recordingID, editorBaseline: baseline)
                            dismiss()
                        } catch { self.error = error.localizedDescription }
                    }
                }.buttonStyle(.glassProminent).controlSize(.large)
                    .disabled(saving || !MacMeetingMetadata(title: title, notes: notes).isValid)
            }
        }.padding(24).frame(minWidth: 520, idealWidth: 620, minHeight: 430)
            .interactiveDismissDisabled(saving)
    }
}
