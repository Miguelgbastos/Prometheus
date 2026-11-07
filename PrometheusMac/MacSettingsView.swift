import AVFoundation
import EventKit
import FoundationModels
import Speech
import SwiftUI
import AppIntents

struct MacSettingsView: View {
    let library: CloudLibraryViewModel
    let recording: MacRecordingController
    let transcription: MacTranscriptionCoordinator
    @State private var showingBackup = false
    @State private var showingBackupInspection = false
    @State private var showingBackupRestore = false
    @AppStorage("macAcceptAutomaticWork") private var acceptAutomaticWork = true
    @AppStorage("macRefinementProfile") private var profile = "quality"
    @AppStorage("macCaptureLanguage") private var language = "pt-BR"
    @State private var locales: [Locale] = []
    @State private var assetMessage = "Verificando recursos…"
    @State private var preparing = false
    @State private var capabilityMessage = "Verificando Apple Intelligence…"

    var body: some View {
        Form {
            AnalysisPreferencesSection()
            Section("Processamento neste Mac") {
                Toggle("Processar automaticamente neste Mac", isOn: $acceptAutomaticWork)
                Text("Pedidos Preferir Mac respeitam a agenda escolhida no iPhone. Alimentação externa equivale a carregamento; Wi‑Fi + carregando exige ambos. Captura, calor excessivo e Modo Pouca Energia têm prioridade. O prazo de 30 minutos vale para a transcrição inicial; o refinamento posterior retoma as etapas já salvas.")
                    .font(.caption).foregroundStyle(.secondary)
                Picker("Perfil padrão dos resumos", selection: $profile) {
                    ForEach(MacRefinementProfile.allCases) { Text($0.title).tag($0.rawValue) }
                }
                Text("Após a transcrição, gera resumo, sugestões e grupos de voz. Pedidos Preferir Mac também refinam o áudio após o fallback do iPhone. Os nomes são manuais e nenhuma tarefa ou evento é criado sem sua confirmação. Mantenha o app aberto; você pode pausar este trabalho aqui.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Idioma de novas gravações do Mac") {
                Picker("Idioma", selection: $language) {
                    Text("Português (Brasil)").tag("pt-BR")
                    ForEach(locales.filter { $0.identifier != "pt-BR" }, id: \.identifier) { locale in
                        Text(Locale.current.localizedString(forIdentifier: locale.identifier) ?? locale.identifier).tag(locale.identifier)
                    }
                }
                Text("Aplica-se somente às próximas gravações feitas neste Mac. Reuniões sincronizadas e transcrições já salvas mantêm seu idioma.")
                    .font(.caption).foregroundStyle(.secondary)
                Text(assetMessage).foregroundStyle(.secondary)
                Button(preparing ? "Preparando recursos…" : "Preparar idioma neste Mac") {
                    preparing = true
                    Task {
                        defer { preparing = false }
                        do { try await MacAppleSpeechRecognizer().prepare(locale: language) }
                        catch { assetMessage = error.localizedDescription; return }
                        assetMessage = await MacAppleSpeechRecognizer.resourceStatus(locale: language)
                    }
                }.disabled(preparing)
            }
            Section("Inteligência local") {
                Text(capabilityMessage)
                Text("Modelo do sistema Apple via Foundation Models. Nenhuma API de IA externa, MLX ou Ollama. O macOS administra o modelo instalado.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("iCloud privado") {
                Toggle("Sincronizar neste Mac", isOn: Binding(get: { library.syncEnabled }, set: { value in
                    library.setSyncEnabled(value)
                    if value { Task { await library.refresh(userInitiated: true) } }
                }))
                Text("Pausa novas transferências, sem apagar a biblioteca ou o áudio. Operações já iniciadas podem terminar. Envios e exclusões pendentes retomam quando você reativar.")
                    .font(.caption).foregroundStyle(.secondary)
                LabeledContent("Biblioteca", value: !library.syncEnabled ? "Sincronização pausada" : library.syncWarning == nil ? "Disponível" : "Offline ou indisponível")
                LabeledContent("Gravações aguardando envio", value: "\(library.pendingCaptureIDs.count)")
                LabeledContent("Exclusões aguardando envio", value: "\(library.pendingDeletionCount)")
                if let last = library.lastRefresh { Text("Última atualização: \(last.formatted())").font(.caption) }
                Button("Atualizar biblioteca") { Task { await library.refresh(userInitiated: true) } }.disabled(library.isRefreshing || !library.syncEnabled)
            }
            Section("Siri e Atalhos") {
                Link("Abrir Atalhos", destination: URL(string: "shortcuts://")!)
                LabeledContent("Experimente dizer", value: "Iniciar gravação no Prometheus")
                Text("Iniciar, pausar, retomar e parar/salvar usam a mesma sessão de gravação. Nenhuma reunião é publicada como entidade na busca do sistema.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Portabilidade") {
                Button("Exportar biblioteca em ZIP") { showingBackup = true }
                Button("Verificar backup salvo") { showingBackupInspection = true }
                Button("Restaurar backup completo") { showingBackupRestore = true }
                Text("Cópia local dos dados disponíveis neste Mac; não baixa áudios automaticamente.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Privacidade e apps Apple") {
                LabeledContent("Microfone", value: AVCaptureDevice.authorizationStatus(for: .audio) == .authorized ? "Autorizado" : "Solicitado ao gravar")
                LabeledContent("Lembretes", value: permission(.reminder))
                LabeledContent("Calendário", value: permission(.event))
                Text("Permissões de Lembretes/Calendário são solicitadas apenas durante a revisão de sugestões. Somente títulos e datas confirmados são enviados; o app não lê seus eventos nem lembretes existentes.")
                    .font(.caption).foregroundStyle(.secondary)
                Text("O áudio original permanece separado das cópias de processamento. Título e notas são sincronizados sem reenviar áudio; edições concorrentes pedem revisão. Excluir uma reunião sincroniza sua exclusão entre os dispositivos.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped).frame(minWidth: 560, idealWidth: 640, minHeight: 580)
        .sheet(isPresented: $showingBackup) {
            NavigationStack { MacLibraryBackupView(library: library, transcription: transcription, recording: recording) }
        }
        .sheet(isPresented: $showingBackupInspection) {
            NavigationStack { LibraryBackupInspectionView(captureActive: recording.hasSession) }
        }
        .sheet(isPresented: $showingBackupRestore) {
            NavigationStack { MacLibraryRestoreView(library: library, recording: recording) }
        }
        .task {
            locales = await SpeechTranscriber.supportedLocales.sorted { $0.identifier < $1.identifier }
            switch SystemLanguageModel.default.availability {
            case .available: capabilityMessage = "Apple Intelligence disponível neste Mac"
            case .unavailable(.appleIntelligenceNotEnabled): capabilityMessage = "Ative Apple Intelligence nos Ajustes do Sistema"
            case .unavailable(.deviceNotEligible): capabilityMessage = "Este Mac não é compatível com o modelo local"
            case .unavailable(.modelNotReady): capabilityMessage = "Os recursos do modelo ainda estão sendo preparados"
            default: capabilityMessage = "Modelo local indisponível neste momento"
            }
        }
        .task(id: language) { assetMessage = await MacAppleSpeechRecognizer.resourceStatus(locale: language) }
    }

    private func permission(_ type: EKEntityType) -> String {
        switch EKEventStore.authorizationStatus(for: type) {
        case .fullAccess: "Autorizado"
        case .writeOnly: "Somente criação"
        case .denied, .restricted: "Não autorizado"
        default: "Ainda não solicitado"
        }
    }
}
