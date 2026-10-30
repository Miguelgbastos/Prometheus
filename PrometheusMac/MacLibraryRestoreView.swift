import Foundation
import Observation
import SwiftUI
import UniformTypeIdentifiers

@MainActor @Observable final class MacLibraryRestoreController {
    private(set) var plan: MacLibraryRestorePlan?
    private(set) var isWorking = false
    private(set) var isCommitting = false
    private(set) var message: String?
    private var task: Task<Void, Never>?
    private var stage: LibraryBackupStage?
    private let stagingRoot: URL
    init(stagingRoot: URL? = nil) {
        self.stagingRoot = stagingRoot ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Prometheus/LibraryRestoreStaging", isDirectory: true)
    }
    func prepare(_ url: URL, store: MacLocalRecordingStore, known: [CloudRecordingEnvelope], capture: @escaping @MainActor () -> Bool) {
        guard !isWorking, !capture() else { return }
        discard(); isWorking = true; message = nil
        task = Task {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() }; isWorking = false; task = nil }
            do {
                let root = stagingRoot
                let worker = Task.detached(priority: .utility) {
                    LibraryBackupStage.cleanupExpired(beneath: root)
                    return try LibraryBackupInspector.stage(url, beneath: root, maximumMeetings: 20, requireAudio: true)
                }
                stage = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                try Task.checkCancellation()
                guard let stage, !capture() else { throw CancellationError() }
                let prepared = try await store.restorePlan(stage, known: known)
                let validator = Task.detached(priority: .utility) {
                    for item in prepared.items {
                        try Task.checkCancellation()
                        try MacRestoreDocument.validateAudio(stage.directory.appendingPathComponent("recordings/\(item.sourceID.uuidString.lowercased())/audio.m4a"), duration: item.document.duration)
                    }
                }
                try await withTaskCancellationHandler { try await validator.value } onCancel: { validator.cancel() }
                try Task.checkCancellation()
                guard !capture() else { throw CancellationError() }
                plan = prepared
            } catch {
                clearStage()
                message = error is CancellationError ? "Preparação cancelada. Nenhuma reunião foi importada." : error.localizedDescription
            }
        }
    }
    func restore(_ expectedID: UUID, library: CloudLibraryViewModel, recording: MacRecordingController) {
        guard !isWorking, !recording.hasSession, !recording.libraryMaintenanceActive, let plan, plan.id == expectedID else { return }
        isWorking = true; isCommitting = true; message = nil; recording.libraryMaintenanceActive = true
        task = Task {
            defer { isWorking = false; isCommitting = false; task = nil; recording.libraryMaintenanceActive = false }
            do {
                let count = try await library.localRecordingStore.restore(plan, known: library.recordings.map(\.envelope))
                await library.enableLocalRecordings()
                await library.reloadLocalRecordings()
                clearStage()
                message = "\(count) reunião(ões) restaurada(s). O áudio e o histórico seguem a configuração de sincronização do iCloud, sem repetir IA."
            } catch {
                clearStage(); message = error.localizedDescription
            }
        }
    }
    func cancel() { guard !isCommitting else { return }; if isWorking { task?.cancel() } else { discard() } }
    func discard() { guard !isWorking else { return }; clearStage(); message = nil }
    func selectionFailed(_ error: Error) { guard !isWorking else { return }; discard(); message = error.localizedDescription }
    private func clearStage() {
        if let stage { try? stage.discard(beneath: stagingRoot) }
        stage = nil; plan = nil
    }
}

struct MacLibraryRestoreReview: View {
    let plan: MacLibraryRestorePlan
    let restore: () -> Void
    var body: some View {
        Section("Revisar recuperação") {
            LabeledContent("Reuniões a recuperar", value: "\(plan.items.count)")
            LabeledContent("Já identificadas nesta biblioteca", value: "\(plan.skipped)")
            Text("Serão criadas novas cópias locais, sem substituir reuniões atuais. Áudio, textos, nomes e resultados serão preservados. A biblioteca usa a versão principal; o histórico completo permanece no backup local e nas próximas exportações.")
                .foregroundStyle(.secondary)
            Text("Com a sincronização ativada, áudio e histórico serão enviados ao seu iCloud privado para aparecer no iPhone atualizado. Com ela pausada, o envio aguarda sua reativação. O ZIP não será modificado e nenhuma tarefa, evento ou processamento de IA será iniciado.")
                .font(.callout).foregroundStyle(.secondary)
            Text("Duplicatas são verificadas pelos IDs e pelo áudio já conhecidos neste Mac. Dados ainda não sincronizados ou áudios reencodificados podem não ser reconhecidos.")
                .font(.caption).foregroundStyle(.secondary)
            Button("Restaurar neste Mac", action: restore).buttonStyle(.borderedProminent).controlSize(.large)
                .disabled(plan.items.isEmpty)
        }
        Section("Reuniões a recuperar") {
            ForEach(plan.items) { item in
                VStack(alignment: .leading) {
                    Text(item.document.title.isEmpty ? "Reunião sem título" : item.document.title).font(.headline)
                    Text("\(item.document.createdAt.formatted()) · \(formattedDuration(item.document.duration))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

struct MacLibraryRestoreView: View {
    @Environment(\.dismiss) private var dismiss
    let library: CloudLibraryViewModel
    let recording: MacRecordingController
    @State private var controller = MacLibraryRestoreController()
    @State private var selecting = false
    @State private var confirming: UUID?
    var body: some View {
        Form {
            Section("Restaurar backup completo") {
                Text("Escolha um ZIP exportado pelo Prometheus com até 20 reuniões e áudio original. A preparação confere os arquivos antes de pedir sua confirmação. Abra apenas cópias de origem confiável; o ZIP não possui assinatura digital.")
                    .foregroundStyle(.secondary)
                if controller.isWorking {
                    ProgressView(controller.isCommitting ? "Restaurando reuniões…" : "Conferindo arquivos e áudio…")
                    Button("Cancelar preparação") { controller.cancel() }.disabled(controller.isCommitting)
                } else {
                    Button("Selecionar backup ZIP") { selecting = true }.buttonStyle(.borderedProminent).controlSize(.large)
                        .disabled(recording.hasSession || recording.libraryMaintenanceActive)
                }
                if recording.hasSession { Text("Finalize a gravação antes de restaurar.").foregroundStyle(.secondary) }
                if let message = controller.message { Text(message).textSelection(.enabled) }
            }
            if let plan = controller.plan, !controller.isWorking {
                MacLibraryRestoreReview(plan: plan) { confirming = plan.id }
            }
        }
        .formStyle(.grouped).frame(minWidth: 560, idealWidth: 680, minHeight: 620)
        .navigationTitle("Restaurar biblioteca")
        .toolbar { ToolbarItem(placement: .cancellationAction) {
            Button("Fechar") { dismiss() }.disabled(controller.isWorking)
        } }
        .interactiveDismissDisabled(controller.isWorking)
        .fileImporter(isPresented: $selecting, allowedContentTypes: [.zip]) { result in
            switch result {
            case let .success(url): controller.prepare(url, store: library.localRecordingStore,
                known: library.recordings.map(\.envelope), capture: { recording.hasSession || recording.libraryMaintenanceActive })
            case let .failure(error): controller.selectionFailed(error)
            }
        }
        .alert("Restaurar cópias neste Mac?", isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }), presenting: confirming) { id in
            Button("Restaurar") { controller.restore(id, library: library, recording: recording); confirming = nil }
            Button("Cancelar", role: .cancel) { confirming = nil }
        } message: { _ in Text("As reuniões existentes e o ZIP original não serão alterados. As cópias recuperadas seguem a configuração de sincronização do iCloud.") }
        .onChange(of: recording.hasSession) { _, active in if active { confirming = nil; controller.cancel() } }
        .onDisappear { controller.cancel() }
    }
}
