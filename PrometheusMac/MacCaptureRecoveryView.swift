import AppKit
import SwiftUI

struct MacCaptureRecoveryView: View {
    let library: CloudLibraryViewModel
    let recording: MacRecordingController
    @Environment(\.dismiss) private var dismiss
    @State private var issues: [MacCaptureRecoveryIssue] = []
    @State private var working = false
    @State private var showArchived = false
    @State private var message: String?
    @State private var archive: URL?
    @State private var task: Task<Void, Never>?

    init(library: CloudLibraryViewModel, recording: MacRecordingController,
         initialIssues: [MacCaptureRecoveryIssue] = []) {
        self.library = library; self.recording = recording
        _issues = State(initialValue: initialIssues)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                Text("Recuperar gravações").font(.title2.bold())
                Spacer()
                Button { dismiss() } label: { Text("Concluído").foregroundStyle(.primary) }.buttonStyle(.bordered).disabled(working)
            }
            Text("Confira as sessões que não foram finalizadas. Você pode tentar recuperá-las ou exportar os arquivos para análise.")
                .foregroundStyle(.secondary)
            Toggle("Mostrar sessões vazias arquivadas", isOn: $showArchived)
                .toggleStyle(.checkbox).disabled(working)
                .onChange(of: showArchived) { Task { await reload() } }
            if issues.isEmpty {
                ContentUnavailableView("Nenhuma sessão pendente", systemImage: "checkmark.circle",
                    description: Text("As sessões recuperáveis aparecerão aqui quando necessário."))
            } else {
                List(issues) { issue in
                    VStack(alignment: .leading, spacing: 10) {
                        Text(issue.title).font(.headline)
                        if let date = issue.createdAt { Text(date, format: .dateTime.day().month().year().hour().minute()).foregroundStyle(.secondary) }
                        Text(issue.files.isEmpty ? "Nenhum arquivo regular foi encontrado nesta sessão." : issue.files.joined(separator: " · "))
                            .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                        HStack {
                            if issue.isArchived {
                                Button("Restaurar aviso", systemImage: "arrow.uturn.backward") { restoreNotice(issue) }
                                    .buttonStyle(.bordered).disabled(working || recording.hasSession)
                            } else if issue.canArchiveEmpty {
                                Button("Arquivar sessão vazia", systemImage: "archivebox") { archiveEmpty(issue) }
                                    .buttonStyle(.bordered).disabled(working || recording.hasSession)
                            } else {
                                Button { recover(issue) } label: { Label("Tentar recuperar", systemImage: "arrow.clockwise").foregroundStyle(.primary) }
                                    .buttonStyle(.bordered).disabled(!issue.canRetry || working || recording.hasSession)
                            }
                            Button { prepareArchive(issue) } label: { Label("Criar cópia para recuperação", systemImage: "square.and.arrow.up").foregroundStyle(.primary) }
                                .buttonStyle(.bordered).disabled(working || recording.hasSession)
                        }
                        if issue.isArchived {
                            Text("Sessão vazia arquivada. Seus arquivos continuam preservados e ela não gera avisos.")
                                .font(.caption).foregroundStyle(.secondary)
                        } else if issue.canArchiveEmpty {
                            Text("Esta sessão está vazia. Arquive para dispensar o aviso; os arquivos serão preservados.")
                                .font(.caption).foregroundStyle(.secondary)
                        } else if !issue.hasAudioData {
                            Text("Esta sessão não contém dados de áudio para recuperar. Os arquivos foram preservados; você pode exportar uma cópia para análise.")
                                .font(.caption).foregroundStyle(.secondary)
                        } else if !issue.canRetry {
                            Text("Exporte uma cópia para inspecionar o áudio e os metadados. O original permanece nesta biblioteca.").font(.caption).foregroundStyle(.secondary)
                        }
                    }.padding(.vertical, 10)
                }.listStyle(.plain)
            }
            if working { ProgressView("Verificando arquivos…") }
            if let message { Text(message).font(.callout).textSelection(.enabled) }
            if let archive { ShareLink("Exportar cópia", item: archive).buttonStyle(.borderedProminent) }
            Text("A recuperação não grava novo áudio nem cria resumos, lembretes ou eventos. Ao recuperar uma reunião, ela seguirá sua configuração de sincronização do iCloud.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(24).frame(minWidth: 580, idealWidth: 680, minHeight: 440, idealHeight: 540)
        .background(Color(nsColor: .windowBackgroundColor))
        .interactiveDismissDisabled(working)
        .task { await reload() }
        .onDisappear {
            task?.cancel()
            if let archive { Task { await library.localRecordingStore.discardRecoveryArchive(archive) } }
        }
    }
    private func reload() async {
        do { issues = try await library.localRecordingStore.recoveryIssues(includeArchived: showArchived) }
        catch { message = error.localizedDescription }
    }
    private func run(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !working, !recording.hasSession, !recording.libraryMaintenanceActive else { return }
        working = true; recording.libraryMaintenanceActive = true; message = nil
        task = Task { @MainActor in
            defer { working = false; recording.libraryMaintenanceActive = false; task = nil }
            do { try await operation() } catch { message = "Não foi possível concluir. Os arquivos foram preservados. " + error.localizedDescription }
            await reload()
        }
    }
    private func recover(_ issue: MacCaptureRecoveryIssue) {
        run {
            _ = try await library.localRecordingStore.recoverSession(issue.id)
            await library.reloadLocalRecordings(recoverInterrupted: true)
            message = "Gravação recuperada e adicionada à biblioteca."
        }
    }
    private func archiveEmpty(_ issue: MacCaptureRecoveryIssue) {
        run {
            try await library.localRecordingStore.archiveEmptySession(issue.id)
            await library.reloadLocalRecordings(recoverInterrupted: true)
            message = "Sessão vazia arquivada. O aviso foi dispensado e os arquivos foram preservados."
        }
    }
    private func restoreNotice(_ issue: MacCaptureRecoveryIssue) {
        run {
            try await library.localRecordingStore.restoreEmptySessionNotice(issue.id)
            await library.reloadLocalRecordings(recoverInterrupted: true)
            message = "Sessão restaurada à lista de revisão."
        }
    }
    private func prepareArchive(_ issue: MacCaptureRecoveryIssue) {
        run {
            if let archive { await library.localRecordingStore.discardRecoveryArchive(archive); self.archive = nil }
            archive = try await library.localRecordingStore.recoveryArchive(issue.id)
            message = "Cópia pronta. Use Exportar cópia e escolha onde salvá-la."
        }
    }
}
