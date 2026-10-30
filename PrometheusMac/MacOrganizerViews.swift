import SwiftUI

#if !PROMETHEUS_ORGANIZER_LAYOUT_CHECKS
private struct MacOrganizerPresentation: Identifiable {
    let request: MacOrganizerRequest
    let sourceIsCurrent: () -> Bool
    let cloudCoordination: (any MeetingOrganizerCloudCoordinating)?
    var id: String { request.id }
}

struct MacOrganizerPanel: View {
    let envelope: CloudRecordingEnvelope
    let transcript: CloudTranscript
    let analysis: CloudMeetingAnalysis
    let sourceIsCurrent: () -> Bool
    var cloudCoordination: (any MeetingOrganizerCloudCoordinating)? = nil
    @State private var presentation: MacOrganizerPresentation?

    var body: some View {
        MeetingPanel("Ações sugeridas", symbol: "checklist") {
            Text("Revise as tarefas e os compromissos encontrados nesta versão da análise. Nada é criado automaticamente.")
                .foregroundStyle(.secondary)
            if analysis.items.contains(where: { $0.organizer == nil && ["actionItem", "followUp", "decision"].contains($0.kind) }) {
                Text("Esta análise usa o formato anterior. Gere o resumo novamente para separar tarefas de eventos e extrair as datas com evidência.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            ForEach([MacOrganizerKind.reminders, .events], id: \.rawValue) { kind in
                if let draft = MacOrganizerRequest.make(envelope: envelope, transcript: transcript, analysis: analysis, kind: kind) {
                    HStack {
                        Text(kind == .reminders ? "\(draft.drafts.count) sugestões de tarefas" : "\(draft.drafts.count) sugestões de agenda")
                        Spacer()
                        Button(kind == .reminders ? "Revisar tarefas" : "Revisar eventos") {
                            // A revisão conserva o mesmo consentimento e a
                            // mesma origem até concluir ou ser cancelada.
                            presentation = .init(request: draft, sourceIsCurrent: sourceIsCurrent, cloudCoordination: cloudCoordination)
                        }
                            .buttonStyle(.glass).controlSize(.large)
                            .accessibilityIdentifier("mac.organizer.\(kind.rawValue)")
                    }
                }
            }
            if MacOrganizerRequest.make(envelope: envelope, transcript: transcript, analysis: analysis, kind: .reminders) == nil
                && MacOrganizerRequest.make(envelope: envelope, transcript: transcript, analysis: analysis, kind: .events) == nil {
                if analysis.items.contains(where: { $0.organizer?.intent == MeetingOrganizerIntent.none && ["actionItem", "followUp"].contains($0.kind) }) {
                    Text("Há ações nas anotações, mas não foi possível classificá-las com segurança como tarefa ou evento. Confira os itens e gere uma nova análise se necessário.").foregroundStyle(.secondary)
                } else {
                    Text("Nenhuma tarefa ou compromisso a revisar nesta análise.").foregroundStyle(.secondary)
                }
            }
        }
        .sheet(item: $presentation) { review in
            MacOrganizerComposer(request: review.request, sourceIsCurrent: review.sourceIsCurrent, cloudCoordination: review.cloudCoordination)
        }
    }
}
#endif

struct MacOrganizerComposer: View {
    @Environment(\.dismiss) private var dismiss
    @State var request: MacOrganizerRequest
    let sourceIsCurrent: () -> Bool
    var cloudCoordination: (any MeetingOrganizerCloudCoordinating)? = nil
    @State private var service: MacOrganizerService
    @State private var authorized = false
    @State private var requesting = false
    @State private var lists: [MacReminderList] = []
    @State private var listID = ""
    @State private var message: String?
    @State private var completed = false
    @State private var creating = false

    init(request: MacOrganizerRequest, sourceIsCurrent: @escaping () -> Bool,
         cloudCoordination: (any MeetingOrganizerCloudCoordinating)? = nil,
         service: MacOrganizerService? = nil) {
        _request = State(initialValue: request)
        self.sourceIsCurrent = sourceIsCurrent
        self.cloudCoordination = cloudCoordination
        _service = State(initialValue: service ?? MacOrganizerService())
    }

    private var selected: [MacOrganizerDraft] { request.drafts.filter(\.selected) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Revisar \(request.kind.title)").font(.title2.bold())
            Text("Somente os títulos, as datas e o local que você confirmar serão enviados. Não anexamos o áudio, a transcrição nem a evidência da reunião.")
                .foregroundStyle(.secondary)
            if cloudCoordination == nil {
                Text("iCloud desativado: a proteção contra duplicações vale somente neste Mac. A criação não será conferida com outros aparelhos.")
                    .font(.callout).foregroundStyle(.secondary)
                    .accessibilityIdentifier("mac.organizer.localOnlyWarning")
            }
            Form {
                ForEach($request.drafts) { $draft in
                    Section {
                        Toggle(isOn: $draft.selected) {
                            Text(service.wasHandled(draft, in: request) ? "Já enviado ou reservado — confira no app Apple" : "Criar este item")
                        }
                        .disabled(service.wasHandled(draft, in: request) || completed)
                        TextField("Título", text: $draft.title, axis: .vertical).disabled(!draft.selected)
                        if let assignee = draft.assignee, !assignee.isEmpty {
                            LabeledContent("Responsável mencionado", value: assignee)
                            Text("Referência da reunião, sem atribuição automática a uma pessoa no Lembretes ou no Calendário.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if let quote = draft.evidenceQuote {
                            DisclosureGroup(draft.evidenceTimeLabel.map { "Trecho de origem · \($0)" } ?? "Trecho de origem") {
                                Text(quote).font(.callout).textSelection(.enabled)
                            }
                        }
                        if let evidence = draft.temporalEvidence, !evidence.isEmpty {
                            LabeledContent("Data e hora na gravação", value: evidence)
                        }
                        if request.kind == .reminders {
                            Toggle("Adicionar prazo", isOn: $draft.includeDueDate).disabled(!draft.selected)
                            if !draft.includeDueDate {
                                Text("O lembrete será criado sem prazo. Nenhuma data foi inventada para esta tarefa.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        if request.kind == .events || draft.includeDueDate {
                            DatePicker(request.kind == .reminders ? "Lembrar em" : "Início", selection: $draft.start)
                                .environment(\.timeZone, draft.timeZoneIdentifier.flatMap(TimeZone.init(identifier:)) ?? .current)
                                .disabled(!draft.selected)
                                .onChange(of: draft.start) { _, _ in draft.scheduleReviewed = false }
                        }
                        if request.kind == .events {
                            DatePicker("Fim", selection: $draft.end)
                                .environment(\.timeZone, draft.timeZoneIdentifier.flatMap(TimeZone.init(identifier:)) ?? .current)
                                .disabled(!draft.selected)
                                .onChange(of: draft.end) { _, _ in draft.scheduleReviewed = false }
                            TextField("Local", text: Binding(get: { draft.location ?? "" }, set: { draft.location = $0.isEmpty ? nil : $0 }))
                                .disabled(!draft.selected)
                        }
                        Text(draft.timeZoneIdentifier.map { "Fuso da gravação: \($0)" }
                            ?? "Fuso original desconhecido. As datas serão exibidas no fuso deste Mac; confira antes de criar.")
                            .font(.caption).foregroundStyle(.secondary)
                        if draft.usesSuggestedDate && (request.kind == .events || draft.includeDueDate) {
                            Text("A data ou o início não foi determinado com segurança. O valor acima é apenas um ponto de partida editável.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if request.kind == .events && draft.usesSuggestedEnd {
                            Text("O fim não foi informado com segurança. A duração de uma hora é provisória, não uma informação extraída da reunião.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if draft.requiresScheduleReview {
                            Toggle("Conferi a data e os horários deste item", isOn: $draft.scheduleReviewed)
                                .disabled(!draft.selected)
                                .accessibilityIdentifier("mac.organizer.scheduleReviewed.\(draft.id)")
                        }
                    }
                    .disabled(completed || creating)
                }
                Section("Destino") {
                    if request.kind == .events {
                        Text("Calendário padrão do Mac. Para escolher outro destino, ajuste o calendário padrão no app Calendário antes de criar.")
                    } else if authorized {
                        Picker("Lista de Lembretes", selection: $listID) {
                            Text("Escolha uma lista").tag("")
                            ForEach(lists) { Text($0.title).tag($0.id) }
                        }
                        if lists.isEmpty { Text("Nenhuma lista editável disponível. Crie uma lista no Lembretes e autorize novamente.") }
                    }
                    if !authorized {
                        Button(requesting ? "Solicitando acesso…" : "Autorizar \(request.kind.title)") {
                            Task { await authorize() }
                        }.disabled(requesting || completed)
                    }
                }
            }
            .formStyle(.grouped)
            .disabled(creating || completed)
            if let error = service.error { Text(error).foregroundStyle(.red) }
            if let message { Text(message).foregroundStyle(completed ? Color.secondary : .red).textSelection(.enabled) }
            if creating { ProgressView("Conferindo o histórico e criando os itens confirmados…") }
            HStack {
                Button(completed ? "Concluído" : "Cancelar") { dismiss() }
                    .keyboardShortcut(.cancelAction).disabled(creating || service.busy || requesting)
                Spacer()
                if !completed {
                    Button("Criar \(selected.count) no \(request.kind.title)") { Task { await create() } }
                        .buttonStyle(.glassProminent).controlSize(.large)
                        .disabled(!authorized || service.busy || creating || requesting || service.error != nil
                            || !MacOrganizerRequest.isReady(selected, kind: request.kind)
                            || (request.kind == .reminders && listID.isEmpty)
                            || selected.contains { service.wasHandled($0, in: request) }
                            || !sourceIsCurrent())
                        .accessibilityIdentifier("mac.organizer.confirm")
                }
            }
        }
        .padding(24).frame(minWidth: 540, idealWidth: 620, maxWidth: 760, minHeight: 520, idealHeight: 640)
        .onAppear {
            for index in request.drafts.indices where service.wasHandled(request.drafts[index], in: request) {
                request.drafts[index].selected = false
            }
        }
        .interactiveDismissDisabled(requesting || service.busy || creating)
    }

    private func authorize() async {
        requesting = true
        defer { requesting = false }
        do {
            guard sourceIsCurrent() else { throw MacOrganizerError.staleSource }
            authorized = try await service.requestAccess(request.kind)
            guard sourceIsCurrent() else {
                authorized = false
                lists = []
                throw MacOrganizerError.staleSource
            }
            if request.kind == .reminders, authorized { lists = service.reminderLists() }
            message = authorized ? nil : MacOrganizerError.permissionOrList.localizedDescription
        } catch { message = error.localizedDescription }
    }
    private func create() async {
        guard !creating else { return }
        creating = true
        defer { creating = false }
        do {
            let count = try await service.createWithCoordination(request, listID: listID.isEmpty ? nil : listID,
                coordination: cloudCoordination, sourceIsCurrent: sourceIsCurrent)
            completed = true
            message = service.creationNotice ?? "\(count) item(ns) criado(s) em \(request.kind.title)."
        } catch {
            if case MacOrganizerError.permissionOrList = error { authorized = false }
            message = error.localizedDescription
        }
    }
}
