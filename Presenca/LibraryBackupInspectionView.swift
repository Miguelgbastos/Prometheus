import SwiftUI
import Observation
import UniformTypeIdentifiers

@MainActor @Observable final class LibraryBackupInspectionController {
    private(set) var isChecking = false
    private(set) var isCancelling = false
    private(set) var completedFiles = 0
    private(set) var totalFiles = 0
    private(set) var result: LibraryBackupInspection?
    private(set) var message: String?
    private var task: Task<Void, Never>?
    private var generation = UUID()

    func start(_ url: URL, captureIsActive: @escaping @MainActor () -> Bool) {
        guard !isChecking else { return }
        result = nil; message = nil
        guard !captureIsActive() else { message = "Finalize a gravação antes de verificar um backup."; return }
        generation = UUID(); let token = generation
        isChecking = true; isCancelling = false; completedFiles = 0; totalFiles = 0
        task = Task {
            let scoped = url.startAccessingSecurityScopedResource()
            defer {
                if scoped { url.stopAccessingSecurityScopedResource() }
                isChecking = false; isCancelling = false; task = nil
            }
            do {
                let target = self
                let worker = Task.detached(priority: .utility) {
                    try LibraryBackupInspector.inspect(url) { completed, total in
                        Task { @MainActor in
                            guard target.generation == token, target.isChecking, !target.isCancelling else { return }
                            target.completedFiles = max(target.completedFiles, completed); target.totalFiles = total
                        }
                    }
                }
                let inspected = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                try Task.checkCancellation()
                guard !captureIsActive() else { throw CancellationError() }
                result = inspected
            } catch {
                message = error is CancellationError ? "Verificação cancelada. Nenhum dado foi importado." : error.localizedDescription
            }
        }
    }
    func cancel() { guard isChecking else { return }; isCancelling = true; task?.cancel() }
    func selectionFailed(_ error: Error) { guard !isChecking else { return }; result = nil; message = "Não foi possível abrir o arquivo. \(error.localizedDescription)" }
}

/// Revisão somente leitura, sem uma confirmação fictícia de restauração.
struct LibraryBackupInspectionContent: View {
    @Bindable var controller: LibraryBackupInspectionController
    let captureActive: Bool
    let choose: () -> Void

    var body: some View {
        Section("Verificar antes de restaurar") {
            Text("Selecione um ZIP exportado pelo Prometheus. A verificação lê todos os arquivos, confere seus tamanhos e integridade e mostra as reuniões encontradas. Não importa dados, não executa IA e não envia nada ao iCloud.")
                .font(.callout).foregroundStyle(.secondary)
            if captureActive { Text("Finalize a gravação para verificar o backup.").foregroundStyle(.secondary) }
            if controller.isChecking {
                ProgressView(controller.isCancelling ? "Cancelando verificação…" : "Verificando backup…")
                if controller.totalFiles > 0 {
                    Text("\(controller.completedFiles) de \(controller.totalFiles) arquivos verificados")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Button("Cancelar verificação", role: .cancel) { controller.cancel() }.disabled(controller.isCancelling)
            } else {
                Button("Selecionar backup ZIP", action: choose).buttonStyle(.borderedProminent).controlSize(.large)
                    .disabled(captureActive)
            }
            if let message = controller.message { Text(message).foregroundStyle(.red) }
        }
        if let result = controller.result {
            Section("Verificação concluída") {
                Text("Integridade dos arquivos conferida. Nada foi restaurado.").font(.headline)
                LabeledContent("Reuniões", value: "\(result.meetings.count)")
                LabeledContent("Arquivos verificados", value: "\(result.verifiedFileCount)")
                LabeledContent("Criado em", value: result.createdAt.formatted(date: .abbreviated, time: .shortened))
                LabeledContent("Origem declarada", value: result.sourceDevice)
                Text(result.includesAudio ? "Contém áudios originais." : "Somente textos: não contém áudios e não é um backup completo das gravações.")
                    .font(.callout).foregroundStyle(.secondary)
                Text("Essa verificação detecta corrupção, mas não comprova quem criou o arquivo: o ZIP não possui assinatura digital. Abra apenas backups de origem confiável.")
                    .font(.footnote).foregroundStyle(.secondary)
                #if os(iOS)
                Text("Para recuperar reuniões, use Restaurar backup completo na Central de privacidade. Esta verificação não importa dados.").font(.footnote).foregroundStyle(.secondary)
                #else
                Text("Para recuperar reuniões locais, use Restaurar backup completo nos Ajustes. Esta tela apenas verifica o ZIP.").font(.footnote).foregroundStyle(.secondary)
                #endif
            }
            Section("Reuniões no arquivo") {
                ForEach(result.meetings) { meeting in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(meeting.title.isEmpty ? "Reunião sem título" : meeting.title).font(.headline)
                        Text(meeting.createdAt.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                        Text("\(meeting.transcriptCount) transcrições/versões · \(meeting.resultCount) análises/resultados")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

struct LibraryBackupInspectionView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    let captureActive: Bool
    @State private var controller = LibraryBackupInspectionController()
    @State private var choosing = false

    var body: some View {
        Form { LibraryBackupInspectionContent(controller: controller, captureActive: captureActive, choose: { choosing = true }) }
            .formStyle(.grouped)
            .navigationTitle("Verificar backup")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #else
            .frame(minWidth: 560, idealWidth: 640, minHeight: 540)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Fechar") { dismiss() } } }
            #endif
            .fileImporter(isPresented: $choosing, allowedContentTypes: [.zip]) { selection in
                switch selection {
                case let .success(url): controller.start(url, captureIsActive: { captureActive })
                case let .failure(error): controller.selectionFailed(error)
                }
            }
            .onChange(of: captureActive) { _, active in if active { controller.cancel() } }
            .onChange(of: phase) { _, phase in
                #if os(iOS)
                if phase == .background { controller.cancel() }
                #endif
            }
            .onDisappear { controller.cancel() }
    }
}

#if os(iOS)
struct PhoneLibraryBackupInspectionView: View {
    @Environment(RecordingEngine.self) private var engine
    var body: some View {
        LibraryBackupInspectionView(captureActive: !engine.state.allowsLaunchRecovery || engine.isFinalizing || engine.recoverableDraft != nil)
    }
}
#endif
