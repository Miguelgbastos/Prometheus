#if os(iOS)
import SwiftUI
import SwiftData
import Observation
import UniformTypeIdentifiers

@MainActor @Observable final class PhoneLibraryRestoreController {
    private(set) var prepared: ValidatedLibraryRestorePlan?
    private(set) var isWorking = false
    private(set) var isCommitting = false
    private(set) var message: String?
    private var task: Task<Void, Never>?
    private var support: URL?

    func prepare(_ url: URL, in context: ModelContext, support: URL,
                 captureIsActive: @escaping @MainActor () -> Bool) {
        guard !isWorking else { return }
        discard(); message = nil
        guard !captureIsActive() else { message = LibraryRestoreError.busy.localizedDescription; return }
        self.support = support; isWorking = true
        let owner = context.container
        task = Task {
            let scoped = url.startAccessingSecurityScopedResource()
            var staged: LibraryBackupStage?
            defer {
                if scoped { url.stopAccessingSecurityScopedResource() }
                isWorking = false; task = nil
                withExtendedLifetime(owner) {}
            }
            do {
                try PhoneLibraryRestore.recover(in: context, support: support)
                let worker = Task.detached(priority: .utility) {
                    let root = PhoneLibraryRestore.stageRoot(support)
                    LibraryBackupStage.cleanupExpired(beneath: root)
                    return try LibraryBackupInspector.stage(url, beneath: root, maximumMeetings: 20, requireAudio: true)
                }
                staged = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                try Task.checkCancellation()
                guard !captureIsActive(), let staged else { throw LibraryRestoreError.busy }
                let plan = try PhoneLibraryRestore.plan(stage: staged, in: context, support: support)
                let validation = Task.detached(priority: .utility) { try PhoneLibraryRestore.validateAudio(plan) }
                let validated = try await withTaskCancellationHandler { try await validation.value } onCancel: { validation.cancel() }
                try Task.checkCancellation()
                guard !captureIsActive() else { throw LibraryRestoreError.busy }
                prepared = validated
            } catch {
                if let staged { try? staged.discard(beneath: PhoneLibraryRestore.stageRoot(support)) }
                message = error is CancellationError ? "Preparação cancelada. Nenhuma reunião foi restaurada." : error.localizedDescription
            }
        }
    }
    func restore(expectedID: UUID, in context: ModelContext, captureIsActive: @escaping @MainActor () -> Bool) {
        guard !isWorking, let prepared, prepared.review.id == expectedID, let support else { return }
        isWorking = true; isCommitting = true; message = nil
        let owner = context.container
        task = Task {
            defer { isWorking = false; isCommitting = false; task = nil; withExtendedLifetime(owner) {} }
            do {
                await Task.yield(); try Task.checkCancellation()
                let count = try PhoneLibraryRestore.commit(prepared, in: context, support: support, captureIsActive: captureIsActive)
                self.prepared = nil
                try? prepared.review.stage.discard(beneath: PhoneLibraryRestore.stageRoot(support))
                let restored = count == 1 ? "1 reunião restaurada." : "\(count) reuniões restauradas."
                message = restored + " As \(prepared.review.skippedCount) já identificadas neste iPhone foram mantidas sem alteração."
            } catch {
                self.prepared = nil
                try? prepared.review.stage.discard(beneath: PhoneLibraryRestore.stageRoot(support))
                message = error is CancellationError ? "Restauração cancelada antes do salvamento." : "A restauração não foi confirmada. \(error.localizedDescription)"
            }
        }
    }
    func cancel() { task?.cancel() }
    func discard() {
        guard !isWorking else { return }
        if let prepared, let support { try? prepared.review.stage.discard(beneath: PhoneLibraryRestore.stageRoot(support)) }
        prepared = nil
    }
    func selectionFailed(_ error: Error) { message = error.localizedDescription }
}

struct PhoneLibraryRestoreReview: View {
    let plan: LibraryRestorePlan
    let busy: Bool
    let captureActive: Bool
    let confirm: () -> Void
    var body: some View {
        Section("Revise antes de restaurar") {
            LabeledContent("Novas cópias recuperadas", value: "\(plan.items.count)")
            LabeledContent("Já neste iPhone, serão ignoradas", value: "\(plan.skippedCount)")
            LabeledContent("Backup criado em", value: plan.stage.inspection.createdAt.formatted(date: .abbreviated, time: .shortened))
            Text("As gravações atuais não serão substituídas. As cópias recebem novos identificadores e seguem a configuração de iCloud já escolhida, podendo aparecer no Mac. Nenhum lembrete ou evento será criado. A restauração não repete a transcrição ou o resumo.")
                .font(.callout).foregroundStyle(.secondary)
            Text("A comparação usa os dados já disponíveis neste iPhone. Gravações ainda não sincronizadas de outro aparelho podem precisar de revisão posterior.")
                .font(.footnote).foregroundStyle(.secondary)
            Text("Os recibos de tarefas/eventos criados anteriormente não fazem parte do backup. Revise as sugestões antes de criar algo nos apps Apple. A verificação de integridade não comprova a autoria do arquivo; use apenas backups confiáveis.")
                .font(.footnote).foregroundStyle(.secondary)
            Button(plan.items.count == 1 ? "Restaurar 1 reunião" : "Restaurar \(plan.items.count) reuniões", action: confirm)
                .buttonStyle(.borderedProminent).controlSize(.large)
                .disabled(busy || captureActive || plan.items.isEmpty)
        }
        if !plan.items.isEmpty {
            Section("Serão recuperadas") {
                ForEach(plan.items) { item in
                    Text(item.title.isEmpty ? "Reunião sem título" : item.title)
                }
            }
        }
    }
}

struct PhoneLibraryRestoreView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var phase
    @Environment(RecordingEngine.self) private var engine
    @State private var controller = PhoneLibraryRestoreController()
    @State private var choosing = false
    @State private var confirming: UUID?
    private var captureActive: Bool { !engine.state.allowsLaunchRecovery || engine.isFinalizing || engine.recoverableDraft != nil }
    var body: some View {
        Form {
            Section("Recuperar do ZIP") {
                Text("Escolha um backup completo do Prometheus, com os áudios e até 20 reuniões. O arquivo será verificado e copiado para uma área privada antes da revisão. É necessário espaço livre para essa cópia. Backups somente de textos continuam disponíveis em Verificar backup salvo, mas ainda não podem ser restaurados.")
                    .font(.callout).foregroundStyle(.secondary)
                if controller.isWorking {
                    ProgressView(controller.isCommitting ? "Salvando reuniões recuperadas…" : "Preparando revisão e validando áudio…")
                    if !controller.isCommitting { Button("Cancelar preparação", role: .cancel) { controller.cancel() } }
                } else {
                    Button("Selecionar backup para restaurar") { choosing = true }
                        .buttonStyle(.borderedProminent).controlSize(.large).disabled(captureActive)
                }
                if captureActive { Text("Finalize a gravação antes de restaurar.").foregroundStyle(.secondary) }
                if let message = controller.message { Text(message).textSelection(.enabled) }
            }
            if let prepared = controller.prepared {
                PhoneLibraryRestoreReview(plan: prepared.review, busy: controller.isWorking, captureActive: captureActive,
                    confirm: { confirming = prepared.review.id })
            }
        }
        .navigationTitle("Restaurar backup").navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.zip]) { result in
            do {
                let url = try result.get(), support = try PhoneLibraryRestore.supportRoot()
                controller.prepare(url, in: context, support: support, captureIsActive: { captureActive })
            } catch { controller.selectionFailed(error) }
        }
        .alert("Restaurar as reuniões revisadas?", isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } })) {
            if let id = confirming {
                Button("Restaurar cópias") { controller.restore(expectedID: id, in: context, captureIsActive: { captureActive }) }
            }
            Button("Cancelar", role: .cancel) {}
        } message: { Text("As atuais serão mantidas. As novas cópias seguirão sua configuração de iCloud. Nenhum evento ou lembrete será criado.") }
        .onChange(of: captureActive) { _, active in if active { controller.cancel(); controller.discard() } }
        .onChange(of: phase) { _, phase in if phase == .background { controller.cancel() } }
        .onDisappear { controller.cancel(); controller.discard() }
    }
}
#endif
