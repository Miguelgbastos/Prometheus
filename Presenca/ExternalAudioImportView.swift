import SwiftUI
import Observation
import UniformTypeIdentifiers

@MainActor @Observable final class ExternalAudioImportController {
    private(set) var prepared: PreparedExternalAudio?
    private(set) var preparing = false
    private(set) var committing = false
    var message: String?
    var title = ""
    var meetingDate = Date()
    private var task: Task<Void, Never>?
    init(prepared: PreparedExternalAudio? = nil) {
        self.prepared = prepared
        self.title = prepared?.suggestedTitle ?? ""
    }
    var canCommit: Bool {
        prepared != nil && !preparing && !committing && !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && title.count <= 512 && meetingDate.timeIntervalSince1970.isFinite
    }
    func prepare(_ url: URL, captureIsActive: @escaping @MainActor () -> Bool) {
        guard !preparing, !committing, prepared == nil else { return }
        guard !captureIsActive() else { message = ExternalAudioImportError.captureActive.localizedDescription; return }
        preparing = true; message = nil
        task = Task {
            let scoped = url.startAccessingSecurityScopedResource()
            defer {
                if scoped { url.stopAccessingSecurityScopedResource() }
                preparing = false; task = nil
            }
            var value: PreparedExternalAudio?
            do {
                value = try await ExternalAudioImport.prepare(url)
                try Task.checkCancellation()
                guard !captureIsActive() else { throw ExternalAudioImportError.captureActive }
                prepared = value
                title = value?.suggestedTitle ?? "Áudio importado"
            } catch {
                if let value { try? ExternalAudioImport.discard(value) }
                message = error is CancellationError ? "Importação cancelada." : error.localizedDescription
            }
        }
    }
    func cancel() {
        guard !committing else { return }
        task?.cancel()
        if let prepared { try? ExternalAudioImport.discard(prepared); self.prepared = nil }
    }
    func commit(captureIsActive: () -> Bool,
                action: @MainActor (PreparedExternalAudio, String, Date) async throws -> Void) async -> Bool {
        guard !committing, !preparing, let prepared else { return false }
        guard !captureIsActive() else { message = ExternalAudioImportError.captureActive.localizedDescription; return false }
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, title.count <= 512,
              meetingDate.timeIntervalSince1970.isFinite else { message = "Revise o nome e a data da reunião."; return false }
        committing = true; message = nil
        defer { committing = false }
        do {
            try await action(prepared, title.trimmingCharacters(in: .whitespacesAndNewlines), meetingDate)
            try? ExternalAudioImport.discard(prepared)
            self.prepared = nil
            return true
        } catch { message = error.localizedDescription; return false }
    }
}

struct ExternalAudioImportView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var controller: ExternalAudioImportController
    @State private var choosingFile = false
    var captureIsActive: @MainActor () -> Bool
    var commit: @MainActor (PreparedExternalAudio, String, Date) async throws -> Void
    init(controller: ExternalAudioImportController = ExternalAudioImportController(),
         captureIsActive: @escaping @MainActor () -> Bool,
         commit: @escaping @MainActor (PreparedExternalAudio, String, Date) async throws -> Void) {
        _controller = State(initialValue: controller)
        self.captureIsActive = captureIsActive; self.commit = commit
    }
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let value = controller.prepared {
                        LabeledContent("Arquivo", value: value.manifest.sourceName)
                        LabeledContent("Duração", value: Duration.seconds(value.manifest.duration).formatted(.time(pattern: .hourMinuteSecond)))
                        LabeledContent("Tamanho", value: ByteCountFormatter.string(fromByteCount: value.manifest.sourceBytes, countStyle: .file))
                        TextField("Nome da reunião", text: $controller.title)
                        DatePicker("Data da reunião", selection: $controller.meetingDate)
                        if value.manifest.converted {
                            Text("Uma cópia M4A será usada para ouvir e processar. O arquivo recebido será preservado neste aparelho.")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    } else {
                        Button("Escolher áudio", systemImage: "waveform.badge.plus") { choosingFile = true }
                            .disabled(controller.preparing)
                        Text("M4A, MP3, WAV, AIFF, CAF ou AAC. Um arquivo por vez, até 2 GB e 12 horas.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Section {
                    Text("O arquivo de origem não será alterado. Ao confirmar, a reunião entra na biblioteca e segue suas preferências de processamento e iCloud.")
                    Text("A cópia no formato recebido fica neste aparelho. A sincronização e o backup atuais usam a cópia M4A da reunião.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if controller.preparing || controller.committing {
                    Section { ProgressView(controller.committing ? "Salvando na biblioteca…" : "Preparando e verificando áudio…") }
                }
                if let error = controller.message {
                    Section { Text(error).foregroundStyle(.red).textSelection(.enabled) }
                }
            }
            .formStyle(.grouped)
            #if os(macOS)
            .safeAreaInset(edge: .top) {
                HStack {
                    Text("Importar áudio").font(.title2.bold())
                    Spacer()
                    Button("Cancelar") { controller.cancel(); dismiss() }.buttonStyle(.glass).disabled(controller.committing)
                    Button("Importar", action: importSelected).buttonStyle(.glassProminent).disabled(!controller.canCommit)
                }.controlSize(.large).padding()
            }
            #else
            .navigationTitle("Importar áudio")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") { controller.cancel(); dismiss() }.disabled(controller.committing)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Importar", action: importSelected).disabled(!controller.canCommit)
                }
            }
            #endif
            .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.audio]) { result in
                switch result {
                case .success(let url): controller.prepare(url, captureIsActive: captureIsActive)
                case .failure(let error):
                    if (error as NSError).code != NSUserCancelledError { controller.message = error.localizedDescription }
                }
            }
        }
        .interactiveDismissDisabled(controller.committing)
        .onChange(of: captureIsActive()) { _, active in
            if active && !controller.committing {
                controller.cancel()
                controller.message = ExternalAudioImportError.captureActive.localizedDescription
            }
        }
        .onDisappear { controller.cancel() }
        #if os(macOS)
        .frame(minWidth: 520, idealWidth: 620, minHeight: 480)
        #endif
    }
    private func importSelected() {
        Task { if await controller.commit(captureIsActive: captureIsActive, action: commit) { dismiss() } }
    }
}
