import SwiftUI

/// Estado de conteúdo compartilhado; controles e navegação são nativos.
struct LibraryBackupSection: View {
    @Bindable var controller: LibraryBackupController
    @Binding var includeAudio: Bool
    let recordingCount: Int
    let captureActive: Bool
    let start: () -> Void
    let save: (URL) -> Void

    var body: some View {
        Section("Backup portátil") {
            Text("Exporta todas as reuniões disponíveis neste aparelho em um ZIP: transcrições, versões de resultados, nomes revisados, anotações e metadados. Não baixa dados de outros aparelhos nem executa IA.")
                .font(.callout).foregroundStyle(.secondary)
            LabeledContent("Reuniões neste aparelho", value: "\(recordingCount)")
            Toggle("Incluir áudios originais", isOn: $includeAudio)
                .disabled(controller.isPreparing)
                .onChange(of: includeAudio) { _, _ in controller.resetPrepared() }
            Text(includeAudio
                ? "Inclui os áudios e as partes originais disponíveis neste aparelho. Se faltar algum original, o backup completo não é publicado. Pode precisar de espaço equivalente ao tamanho dos áudios."
                : "Somente textos e metadados. Este arquivo NÃO contém os áudios e não é um backup completo das gravações.")
                .font(.footnote).foregroundStyle(.secondary)
            Text("O ZIP não é protegido por senha. Guarde-o em um destino seguro. Os originais não são alterados. A restauração exige uma revisão e confirmação separadas no iPhone; não há restauração automática.")
                .font(.footnote).foregroundStyle(.secondary)
            if captureActive {
                Text("Finalize a gravação para preparar o backup.").foregroundStyle(.secondary)
            }
            if controller.isPreparing {
                ProgressView(controller.isCancelling ? "Cancelando preparação…" : "Preparando cópia local…")
                if let progress = controller.progress {
                    Text("\(progress.completedFiles) de \(progress.totalFiles) arquivos · \(ByteCountFormatter.string(fromByteCount: Int64(clamping: progress.copiedAudioBytes), countStyle: .file)) de áudio copiado")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Button("Cancelar preparação", role: .cancel) { controller.cancel() }.disabled(controller.isCancelling)
            } else {
                Button(controller.preparedURL == nil ? "Preparar ZIP da biblioteca" : "Preparar nova cópia", action: start)
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    .disabled(captureActive || recordingCount == 0)
            }
            if let url = controller.preparedURL {
                Text("Cópia local preparada. Nada foi compartilhado ainda. Escolha um destino para guardar o arquivo.")
                    .font(.callout).foregroundStyle(.secondary)
                Button("Salvar ou compartilhar ZIP") { save(url) }.disabled(controller.isPreparing)
                Button("Remover somente a cópia temporária") { controller.discardPrepared() }.disabled(controller.isPreparing)
            }
            if let message = controller.errorMessage { Text(message).foregroundStyle(.red) }
            Text("Cópias temporárias com mais de 24 horas são limpas na próxima preparação. Um arquivo salvo fora do app fica sob seu controle.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

#if os(iOS)
import SwiftData

struct PhoneLibraryBackupView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var phase
    @Environment(RecordingEngine.self) private var engine
    @Query private var recordings: [Recording]
    @State private var controller = LibraryBackupController()
    @State private var includeAudio = true
    @State private var shared: SharedBackup?
    private struct SharedBackup: Identifiable { let id = UUID(); let url: URL }
    private var captureActive: Bool { !engine.state.allowsLaunchRecovery || engine.isFinalizing || engine.recoverableDraft != nil }

    var body: some View {
        Form {
            LibraryBackupSection(controller: controller, includeAudio: $includeAudio,
                recordingCount: recordings.count, captureActive: captureActive, start: prepare,
                save: { shared = .init(url: $0) })
        }
        .navigationTitle("Exportar biblioteca")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $shared) { MeetingExportShareSheet(fileURL: $0.url, subject: "Backup do Prometheus") }
        .onChange(of: captureActive) { _, active in if active { controller.cancel() } }
        .onChange(of: phase) { _, phase in if phase == .background { controller.cancel() } }
        .onDisappear { controller.cancel() }
    }
    private func prepare() {
        let audio = includeAudio
        controller.start(includeAudio: audio, sourceDevice: "iPhone", captureIsActive: { captureActive }) {
            try PhoneLibraryBackup.inputs(recordings: context.fetch(FetchDescriptor<Recording>()), includeAudio: audio)
        }
    }
}
#endif
