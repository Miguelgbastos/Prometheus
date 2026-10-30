import EventKit
#if os(iOS)
import EventKitUI
#endif
import Observation
import SwiftUI

/// Apenas navegação em primeiro plano. Não indexa reuniões no Spotlight,
/// não expõe transcrições a Siri e não cria itens nos apps Apple.
@MainActor @Observable final class MeetingReviewNavigation {
    static let shared = MeetingReviewNavigation()
    private(set) var revision = 0
    var pending = false
    var targetRecordingID: UUID?
    func request() { targetRecordingID = nil; pending = true; revision += 1 }
}

nonisolated enum AnalysisItemKind: String, Codable, Sendable, CaseIterable {
    case keyPoint, topic, decision, actionItem, followUp

    var title: String {
        switch self {
        case .keyPoint: "Pontos principais"
        case .topic: "Tópicos"
        case .decision: "Decisões"
        case .actionItem: "Tarefas"
        case .followUp: "Follow-ups"
        }
    }
}

/// Dados mínimos que podem ser criados nos apps Apple. Não contém áudio,
/// transcrição, notas da reunião, nomes de falantes ou links de arquivos.
nonisolated struct AppleReminderDraft: Identifiable, Equatable, Sendable {
    let id: UUID
    var title: String
    var dueDate: Date
    var recordingID: UUID? = nil
    var creationKey: String? = nil
    var includeDueDate = true
    var timeZoneIdentifier: String? = nil
    var evidenceQuote: String? = nil
    var temporalEvidence: String? = nil
    var usesSuggestedDate = false
    var scheduleReviewed = false

    init(id: UUID = UUID(), title: String, dueDate: Date) {
        self.id = id
        self.title = title
        self.dueDate = dueDate
    }
}

/// Agrupa lembretes que já foram selecionados e revisados pela pessoa antes
/// de qualquer gravação no app Lembretes. O batch nunca é criado sozinho.
nonisolated struct AppleReminderBatchDraft: Identifiable, Equatable, Sendable {
    let id: UUID
    var reminders: [AppleReminderDraft]

    init(id: UUID = UUID(), reminders: [AppleReminderDraft]) {
        self.id = id
        self.reminders = reminders
    }
}

nonisolated struct AppleCalendarEventDraft: Identifiable, Equatable, Sendable {
    let id: UUID
    var title: String
    var startDate: Date
    var endDate: Date
    var location: String? = nil
    var timeZoneIdentifier: String? = nil
    var recordingID: UUID? = nil
    var creationKey: String? = nil
    var evidenceQuote: String? = nil
    var temporalEvidence: String? = nil
    var usesSuggestedDate = false
    var usesSuggestedEnd = false
    var scheduleReviewed = false

    init(id: UUID = UUID(), title: String, startDate: Date, endDate: Date) {
        self.id = id
        self.title = title
        self.startDate = startDate
        self.endDate = endDate
    }
}

/// Uma cópia pequena e independente do modelo SwiftData para que as regras de
/// sugestão possam ser testadas sem abrir a base local nem chamar EventKit.
nonisolated struct AppleOrganizerSuggestionSource: Identifiable, Equatable, Sendable {
    let id: UUID
    let kind: AnalysisItemKind
    let text: String
    let dueDate: Date?
    var organizer: MeetingOrganizerMetadata? = nil
    var sourceTimestamp: TimeInterval? = nil
    var assignee: String? = nil

    init(id: UUID, kind: AnalysisItemKind, text: String, dueDate: Date?, organizer: MeetingOrganizerMetadata? = nil,
         sourceTimestamp: TimeInterval? = nil, assignee: String? = nil) {
        self.id = id
        self.kind = kind
        self.text = text
        self.dueDate = dueDate
        self.organizer = organizer
        self.sourceTimestamp = sourceTimestamp
        self.assignee = assignee
    }
}

nonisolated struct AppleOrganizerSuggestion: Identifiable, Equatable, Sendable {
    let id: UUID
    let title: String
    let scheduledDate: Date
    /// Indica que o horário é apenas um ponto de partida para a tela de
    /// revisão, e nunca uma data inferida tratada como fato da reunião.
    let usesSuggestedDate: Bool
    var endDate: Date? = nil
    var location: String? = nil
    var timeZoneIdentifier: String? = nil
    var temporalEvidence: String? = nil
    var usesSuggestedEnd = true
    var evidenceQuote: String? = nil
    var sourceTimestamp: TimeInterval? = nil
    var assignee: String? = nil
    var organizer: MeetingOrganizerMetadata? = nil

    init(id: UUID, title: String, scheduledDate: Date, usesSuggestedDate: Bool) {
        self.id = id
        self.title = title
        self.scheduledDate = scheduledDate
        self.usesSuggestedDate = usesSuggestedDate
    }
}

nonisolated enum AppleOrganizerDraftPolicy {
    static func reminderDraft(
        kind: AnalysisItemKind,
        text: String,
        dueDate: Date
    ) -> AppleReminderDraft? {
        guard supportsReminder(kind: kind), let title = normalizedTitle(text) else { return nil }
        return AppleReminderDraft(title: title, dueDate: dueDate)
    }

    static func calendarEventDraft(
        kind: AnalysisItemKind,
        text: String,
        startDate: Date,
        endDate: Date
    ) -> AppleCalendarEventDraft? {
        guard supportsCalendarEvent(kind: kind), endDate > startDate,
              let title = normalizedTitle(text) else { return nil }
        return AppleCalendarEventDraft(title: title, startDate: startDate, endDate: endDate)
    }

    static func supportsReminder(kind: AnalysisItemKind) -> Bool {
        switch kind {
        case .actionItem, .followUp: true
        case .keyPoint, .topic, .decision: false
        }
    }

    static func supportsCalendarEvent(kind: AnalysisItemKind) -> Bool {
        switch kind {
        case .decision, .actionItem, .followUp: true
        case .keyPoint, .topic: false
        }
    }

    private static func normalizedTitle(_ text: String) -> String? {
        let title = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? nil : title
    }
}

nonisolated enum AppleOrganizerSuggestionPolicy {
    /// Gera apenas candidatos. A seleção, edição e criação ficam sempre na UI.
    static func reminderSuggestions(
        from sources: [AppleOrganizerSuggestionSource],
        defaultDate: Date
    ) -> [AppleOrganizerSuggestion] {
        sources.compactMap { source in
            guard MeetingAnalysisPrompt.permitsFutureSuggestion(source.text) else { return nil }
            if let organizer = source.organizer {
                guard organizer.isValid, organizer.intent == .task else { return nil }
            }
            let timing = source.organizer.map(MeetingOrganizerDatePolicy.resolve)
            guard let draft = AppleOrganizerDraftPolicy.reminderDraft(
                kind: source.kind,
                text: source.text,
                dueDate: timing?.start ?? source.dueDate ?? defaultDate
            ) else { return nil }
            var suggestion = AppleOrganizerSuggestion(
                id: source.id,
                title: draft.title,
                scheduledDate: draft.dueDate,
                usesSuggestedDate: timing?.start != nil ? timing!.requiresDateReview : source.dueDate == nil
            )
            suggestion.temporalEvidence = source.organizer?.dateText
            suggestion.timeZoneIdentifier = source.organizer?.context?.timeZoneIdentifier
            suggestion.evidenceQuote = source.organizer?.quote
            suggestion.sourceTimestamp = source.sourceTimestamp
            suggestion.assignee = source.assignee
            suggestion.organizer = source.organizer
            return suggestion
        }
    }

    static func calendarSuggestions(
        from sources: [AppleOrganizerSuggestionSource],
        defaultStartDate: Date,
        duration: TimeInterval = 3_600
    ) -> [AppleOrganizerSuggestion] {
        sources.compactMap { source in
            guard MeetingAnalysisPrompt.permitsFutureSuggestion(source.text) else { return nil }
            // Análises antigas não distinguem um encontro de um trabalho.
            // Não transformar actionItem genérico em evento. Regenerar a
            // análise produz intent explícito; a transcrição antiga fica salva.
            guard let organizer = source.organizer,
                  organizer.isValid, organizer.intent == .event else { return nil }
            let timing = source.organizer.map(MeetingOrganizerDatePolicy.resolve)
            let startDate = timing?.start ?? source.dueDate ?? defaultStartDate
            guard let draft = AppleOrganizerDraftPolicy.calendarEventDraft(
                kind: source.kind,
                text: source.text,
                startDate: startDate,
                endDate: timing?.end ?? startDate.addingTimeInterval(duration)
            ) else { return nil }
            var suggestion = AppleOrganizerSuggestion(
                id: source.id,
                title: draft.title,
                scheduledDate: draft.startDate,
                usesSuggestedDate: timing?.start != nil ? timing!.requiresDateReview : source.dueDate == nil
            )
            suggestion.endDate = timing?.end
            suggestion.usesSuggestedEnd = timing?.requiresEndReview ?? true
            suggestion.location = source.organizer?.location
            suggestion.timeZoneIdentifier = source.organizer?.context?.timeZoneIdentifier
            suggestion.temporalEvidence = [source.organizer?.dateText, source.organizer?.startTimeText, source.organizer?.endTimeText]
                .compactMap { $0 }.joined(separator: " · ")
            suggestion.evidenceQuote = source.organizer?.quote
            suggestion.sourceTimestamp = source.sourceTimestamp
            suggestion.assignee = source.assignee
            suggestion.organizer = source.organizer
            return suggestion
        }
    }

    static func reminderDrafts(
        from suggestions: [AppleOrganizerSuggestion], recordingID: UUID? = nil
    ) -> [AppleReminderDraft] {
        suggestions.map { suggestion in
            var draft = AppleReminderDraft(id: suggestion.id, title: suggestion.title, dueDate: suggestion.scheduledDate)
            draft.recordingID = recordingID
            draft.creationKey = recordingID.map { receiptKey(for: $0, suggestion: suggestion, intent: .task) }
            draft.includeDueDate = !suggestion.usesSuggestedDate
            draft.timeZoneIdentifier = suggestion.timeZoneIdentifier
            draft.evidenceQuote = suggestion.evidenceQuote
            draft.temporalEvidence = suggestion.temporalEvidence
            draft.usesSuggestedDate = suggestion.usesSuggestedDate
            return draft
        }
    }

    static func calendarEventDrafts(
        from suggestions: [AppleOrganizerSuggestion],
        duration: TimeInterval = 3_600, recordingID: UUID? = nil
    ) -> [AppleCalendarEventDraft] {
        suggestions.map { suggestion in
            var draft = AppleCalendarEventDraft(
                id: suggestion.id,
                title: suggestion.title,
                startDate: suggestion.scheduledDate,
                endDate: suggestion.endDate ?? suggestion.scheduledDate.addingTimeInterval(duration)
            )
            draft.location = suggestion.location
            draft.timeZoneIdentifier = suggestion.timeZoneIdentifier
            draft.recordingID = recordingID
            draft.creationKey = recordingID.map { receiptKey(for: $0, suggestion: suggestion, intent: .event) }
            draft.evidenceQuote = suggestion.evidenceQuote
            draft.temporalEvidence = suggestion.temporalEvidence
            draft.usesSuggestedDate = suggestion.usesSuggestedDate
            draft.usesSuggestedEnd = suggestion.usesSuggestedEnd
            return draft
        }
    }

    static func receiptKey(for recordingID: UUID, suggestion: AppleOrganizerSuggestion, intent: MeetingOrganizerIntent) -> String {
        MeetingOrganizerIdentity.key(recordingID: recordingID, intent: intent, quote: suggestion.evidenceQuote,
            title: suggestion.title, sourceTimestamp: suggestion.sourceTimestamp, assignee: suggestion.assignee,
            dateText: suggestion.organizer?.dateText, startTimeText: suggestion.organizer?.startTimeText,
            endTimeText: suggestion.organizer?.endTimeText, location: suggestion.organizer?.location)
    }
}

#if os(iOS)
struct AppleReminderList: Identifiable, Hashable {
    let id: String
    let title: String
}

@MainActor @Observable
final class AppleOrganizerService {
    private let store = EKEventStore()
    private let rootOverride: URL?
    private(set) var receipts: [String: String] = [:]
    private(set) var historyError: String?
    private(set) var creationNotice: String?
    private(set) var busy = false

    init(root: URL? = nil) {
        rootOverride = root
        do { try reloadReceipts() }
        catch { historyError = MeetingOrganizerCreationError.invalid.localizedDescription }
    }

    func wasHandled(_ key: String?) -> Bool { key.map { receipts[$0] != nil } ?? false }

    var hasReminderAccess: Bool {
        EKEventStore.authorizationStatus(for: .reminder) == .fullAccess
    }

    func reminderLists() -> [AppleReminderList] {
        store.calendars(for: .reminder)
            .filter(\.allowsContentModifications)
            .map { AppleReminderList(id: $0.calendarIdentifier, title: $0.title) }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    func requestReminderAccess() async throws -> Bool {
        try await withCheckedThrowingContinuation { continuation in
            store.requestFullAccessToReminders { granted, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: granted)
                }
            }
        }
    }

    func saveReminders(_ drafts: [AppleReminderDraft], listIdentifier: String,
                       coordination: (any MeetingOrganizerCloudCoordinating)?, sourceIsCurrent: () -> Bool) async throws {
        guard !drafts.isEmpty, drafts.count <= 100, Set(drafts.map(\.id)).count == drafts.count,
              let id = drafts.first?.recordingID,
              drafts.allSatisfy({ $0.recordingID == id && $0.creationKey != nil && !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                  && $0.title.count <= 1_000 && $0.dueDate.timeIntervalSince1970.isFinite
                  && (!$0.includeDueDate || !$0.usesSuggestedDate || $0.scheduleReviewed) }) else { throw AppleOrganizerError.invalidDraft }
        guard hasReminderAccess else { throw AppleOrganizerError.reminderAccessDenied }
        guard let list = store.calendar(withIdentifier: listIdentifier),
              list.allowsContentModifications else {
            throw AppleOrganizerError.listUnavailable
        }
        try await performCreation(recordingID: id, keys: drafts.compactMap(\.creationKey), coordination: coordination,
                                  sourceIsCurrent: sourceIsCurrent) {
            do {
                for draft in drafts {
                    let reminder = EKReminder(eventStore: store)
                    reminder.title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    reminder.calendar = list
                    if draft.includeDueDate {
                        var calendar = Calendar(identifier: .gregorian)
                        calendar.timeZone = draft.timeZoneIdentifier.flatMap(TimeZone.init(identifier:)) ?? .current
                        let components = calendar.dateComponents([.calendar, .timeZone, .year, .month, .day, .hour, .minute], from: draft.dueDate)
                        reminder.startDateComponents = components
                        reminder.dueDateComponents = components
                    }
                    try store.save(reminder, commit: false)
                }
                try store.commit()
            } catch { store.reset(); throw error }
        }
    }

    var hasCalendarAccess: Bool {
        let status = EKEventStore.authorizationStatus(for: .event)
        return status == .writeOnly || status == .fullAccess
    }

    func requestCalendarAccess() async throws -> Bool { try await store.requestWriteOnlyAccessToEvents() }

    func saveEvent(_ draft: AppleCalendarEventDraft, coordination: (any MeetingOrganizerCloudCoordinating)?,
                   sourceIsCurrent: () -> Bool) async throws {
        guard let id = draft.recordingID, let key = draft.creationKey,
              !draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, draft.title.count <= 1_000,
              draft.startDate.timeIntervalSince1970.isFinite, draft.endDate.timeIntervalSince1970.isFinite,
              draft.endDate > draft.startDate, (!(draft.usesSuggestedDate || draft.usesSuggestedEnd) || draft.scheduleReviewed)
        else { throw AppleOrganizerError.invalidDraft }
        guard hasCalendarAccess, let calendar = store.defaultCalendarForNewEvents else { throw AppleOrganizerError.calendarUnavailable }
        try await performCreation(recordingID: id, keys: [key], coordination: coordination, sourceIsCurrent: sourceIsCurrent) {
            do {
                let event = makeEvent(from: draft)
                event.calendar = calendar
                try store.save(event, span: .thisEvent, commit: true)
            } catch { store.reset(); throw error }
        }
    }

    private func makeEvent(from draft: AppleCalendarEventDraft) -> EKEvent {
        let event = EKEvent(eventStore: store)
        event.title = draft.title
        event.startDate = draft.startDate
        event.endDate = draft.endDate
        event.location = draft.location
        event.timeZone = draft.timeZoneIdentifier.flatMap(TimeZone.init(identifier:))
        return event
    }

    /// O callback só executa após reservas duráveis e a segunda conferência
    /// de origem. Testes usam um callback sintético, nunca o EventStore real.
    func performCreation(recordingID: UUID, keys: [String], coordination: (any MeetingOrganizerCloudCoordinating)?,
                         sourceIsCurrent: () -> Bool, write: () throws -> Void) async throws {
        guard !busy, historyError == nil else { throw MeetingOrganizerCreationError.invalid }
        guard !keys.isEmpty, keys.count <= 100, Set(keys).count == keys.count, keys.allSatisfy({ $0.count == 64 }) else {
            throw MeetingOrganizerCreationError.invalid
        }
        guard sourceIsCurrent() else { throw MeetingOrganizerCreationError.changed }
        busy = true; creationNotice = nil
        defer { busy = false }
        try reloadReceipts()
        guard keys.allSatisfy({ receipts[$0] == nil }) else { throw MeetingOrganizerCreationError.alreadyHandled }
        var next = receipts
        for key in keys { next[key] = "reserved" }
        try persist(next)
        var claim: MeetingOrganizerCreationClaim?
        do {
            claim = try await coordination?.reserve(recordingID: recordingID, keys: keys)
            if let claim {
                guard claim.recordingID == recordingID, claim.keys.count == keys.count, Set(claim.keys) == Set(keys) else {
                    throw MeetingOrganizerCreationError.invalid
                }
            }
            try Task.checkCancellation()
            guard sourceIsCurrent() else { throw MeetingOrganizerCreationError.changed }
        } catch {
            if let claim { try? await coordination?.finish(claim, outcome: .cancelled) }
            try updateReceipts(keys, state: nil)
            throw error
        }
        do { try write() }
        catch {
            // Commit pode ter ocorrido apesar do erro. Não repetir às cegas.
            try? updateReceipts(keys, state: "uncertain")
            if let claim { try? await coordination?.finish(claim, outcome: .uncertain) }
            throw error
        }
        do { try updateReceipts(keys, state: "created") }
        catch { creationNotice = "Item criado. O histórico local precisa de conferência; a reserva impede uma nova criação." }
        if let claim {
            do { try await coordination?.finish(claim, outcome: .created) }
            catch { creationNotice = "Item criado. A confirmação no iCloud ficou pendente; a reserva impede duplicações." }
        }
    }

    private func receiptURL() throws -> URL {
        let root = try rootOverride ?? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: true).appendingPathComponent("Prometheus/Organizer", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root.appendingPathComponent("phone-receipts-v1.json")
    }
    private func reloadReceipts() throws {
        let url = try receiptURL()
        guard FileManager.default.fileExists(atPath: url.path) else { receipts = [:]; return }
        let data = try Data(contentsOf: url)
        guard data.count <= 2_097_152 else { throw MeetingOrganizerCreationError.invalid }
        let values = try JSONDecoder().decode([String: String].self, from: data)
        guard values.count <= 10_000, values.allSatisfy({ $0.key.count == 64 && ["reserved", "created", "uncertain"].contains($0.value) }) else {
            throw MeetingOrganizerCreationError.invalid
        }
        receipts = values
    }
    private func persist(_ values: [String: String]) throws {
        try JSONEncoder().encode(values).write(to: receiptURL(), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        receipts = values
    }
    private func updateReceipts(_ keys: [String], state: String?) throws {
        // Outra janela pode gravar outras chaves durante um await de rede.
        // Atualizar somente as reservas desta operação, nunca o snapshot velho.
        try reloadReceipts()
        var current = receipts
        for key in keys {
            guard current[key] == "reserved" else { throw MeetingOrganizerCreationError.invalid }
            if let state { current[key] = state } else { current.removeValue(forKey: key) }
        }
        try persist(current)
    }
}

enum AppleOrganizerError: LocalizedError {
    case listUnavailable
    case reminderAccessDenied
    case invalidDraft, calendarUnavailable

    var errorDescription: String? {
        switch self {
        case .listUnavailable: "A lista de Lembretes escolhida não está disponível para edição."
        case .reminderAccessDenied: "O acesso a Lembretes não foi autorizado. Você pode alterá-lo nos Ajustes do iPhone."
        case .invalidDraft: "Revise o título, as datas e os horários sugeridos antes de confirmar."
        case .calendarUnavailable: "Autorize o Calendário e configure um calendário padrão no app Calendário."
        }
    }
}

struct AppleReminderBatchComposer: View {
    @Environment(\.dismiss) private var dismiss
    @State private var reminders: [AppleReminderDraft]
    @State private var selectedListID = ""
    @State private var lists: [AppleReminderList] = []
    @State private var isSaving = false
    @State private var errorMessage: String?
    @State private var completed = false
    let service: AppleOrganizerService
    let coordination: (any MeetingOrganizerCloudCoordinating)?
    let sourceIsCurrent: () -> Bool

    init(batch: AppleReminderBatchDraft, service: AppleOrganizerService,
         coordination: (any MeetingOrganizerCloudCoordinating)? = nil, sourceIsCurrent: @escaping () -> Bool) {
        _reminders = State(initialValue: batch.reminders)
        self.service = service
        self.coordination = coordination
        self.sourceIsCurrent = sourceIsCurrent
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Lembretes selecionados") {
                    ForEach($reminders) { $reminder in
                        VStack(alignment: .leading, spacing: 10) {
                            TextField("Título", text: $reminder.title, axis: .vertical)
                            if let quote = reminder.evidenceQuote { Text("Trecho: “\(quote)”").font(.footnote).foregroundStyle(.secondary) }
                            if let literal = reminder.temporalEvidence, !literal.isEmpty { Text("Na reunião: \(literal)").font(.caption).foregroundStyle(.secondary) }
                            Toggle("Adicionar prazo", isOn: $reminder.includeDueDate)
                            if reminder.includeDueDate {
                                AppleOrganizerDatePicker(title: "Lembrar em", selection: $reminder.dueDate)
                                    .environment(\.timeZone, reminder.timeZoneIdentifier.flatMap(TimeZone.init(identifier:)) ?? .current)
                                    .onChange(of: reminder.dueDate) { _, _ in reminder.scheduleReviewed = false }
                                if reminder.usesSuggestedDate {
                                    Text("A data acima é apenas um ponto de partida. Escolha e confirme o prazo desejado.").font(.footnote).foregroundStyle(.secondary)
                                    Toggle("Conferi o prazo", isOn: $reminder.scheduleReviewed)
                                }
                            } else { Text("Será criado sem prazo.").font(.footnote).foregroundStyle(.secondary) }
                            if let zone = reminder.timeZoneIdentifier { Text("Fuso da gravação: \(zone)").font(.caption).foregroundStyle(.secondary) }
                        }
                        .disabled(completed)
                    }
                }
                Section("Lista") {
                    if lists.isEmpty {
                        Text("A lista será escolhida depois de você autorizar o acesso a Lembretes.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        Picker("Salvar em", selection: $selectedListID) {
                            ForEach(lists) { list in
                                Text(list.title).tag(list.id)
                            }
                        }
                    }
                }
                Section {
                    Text("Somente o título e o prazo que você confirmar serão enviados ao app Lembretes. Os trechos exibidos para revisão não são enviados.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if coordination == nil {
                        Text("Sincronização pausada: a proteção contra duplicações vale apenas neste iPhone.").font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if let errorMessage {
                    Section { Text(errorMessage).foregroundStyle(.red) }
                }
                if let error = service.historyError { Section { Text(error).foregroundStyle(.red) } }
                if let notice = service.creationNotice { Section { Text(notice).foregroundStyle(.secondary) } }
            }
            .disabled(isSaving || completed)
            .navigationTitle(reminders.count == 1 ? "Novo lembrete" : "Criar lembretes")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(completed ? "Concluído" : "Cancelar") { dismiss() }.disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if !completed {
                        Button(service.hasReminderAccess ? "Criar \(reminders.count)" : "Autorizar Lembretes", systemImage: "checkmark") {
                            Task { await save() }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(isSaving || service.historyError != nil || reminders.isEmpty || reminders.contains {
                            $0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || service.wasHandled($0.creationKey)
                                || ($0.includeDueDate && $0.usesSuggestedDate && !$0.scheduleReviewed)
                        })
                    }
                }
            }
        }
        .task {
            if service.hasReminderAccess { lists = service.reminderLists(); selectedListID = lists.first?.id ?? "" }
        }
        .interactiveDismissDisabled(isSaving)
    }

    private func save() async {
        guard !isSaving, !completed else { return }
        isSaving = true
        defer { isSaving = false }
        do {
            guard sourceIsCurrent() else { throw MeetingOrganizerCreationError.changed }
            if !service.hasReminderAccess {
                guard try await service.requestReminderAccess() else {
                    throw AppleOrganizerError.reminderAccessDenied
                }
                // Autorizar acesso não cria nada. Primeiro mostramos as listas
                // disponíveis para a pessoa confirmar a escolha e tocar em
                // "Criar" uma segunda vez.
                lists = service.reminderLists()
                guard sourceIsCurrent() else { throw MeetingOrganizerCreationError.changed }
                selectedListID = lists.first?.id ?? ""
                guard !selectedListID.isEmpty else { throw AppleOrganizerError.listUnavailable }
                return
            }
            lists = service.reminderLists()
            if selectedListID.isEmpty { selectedListID = lists.first?.id ?? "" }
            guard !selectedListID.isEmpty else { throw AppleOrganizerError.listUnavailable }
            try await service.saveReminders(reminders, listIdentifier: selectedListID,
                coordination: coordination, sourceIsCurrent: sourceIsCurrent)
            completed = true
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}

/// Revisão nativa antes da escrita. O editor EventKit antigo só avisava depois
/// do commit, impedindo validar a origem/reservar recibos antes de salvar.
struct AppleCalendarEventEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var draft: AppleCalendarEventDraft
    let service: AppleOrganizerService
    var coordination: (any MeetingOrganizerCloudCoordinating)? = nil
    let sourceIsCurrent: () -> Bool
    @State private var saving = false
    @State private var completed = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Evento selecionado") {
                    TextField("Título", text: $draft.title, axis: .vertical)
                    AppleOrganizerDatePicker(title: "Início", selection: $draft.startDate)
                        .onChange(of: draft.startDate) { _, _ in draft.scheduleReviewed = false }
                    AppleOrganizerDatePicker(title: "Fim", selection: $draft.endDate)
                        .onChange(of: draft.endDate) { _, _ in draft.scheduleReviewed = false }
                    TextField("Local (opcional)", text: Binding(get: { draft.location ?? "" }, set: { draft.location = $0.isEmpty ? nil : $0 }))
                    if draft.usesSuggestedDate || draft.usesSuggestedEnd {
                        Text("Revise os horários. \(draft.usesSuggestedDate ? "O início não foi confirmado na gravação. " : "")\(draft.usesSuggestedEnd ? "A duração é apenas sugerida." : "")")
                            .font(.footnote).foregroundStyle(.secondary)
                        Toggle("Conferi a data e a duração", isOn: $draft.scheduleReviewed)
                    }
                    if let zone = draft.timeZoneIdentifier { Text("Fuso da gravação: \(zone)").font(.caption).foregroundStyle(.secondary) }
                }.disabled(completed)
                if let quote = draft.evidenceQuote {
                    Section("Evidência na reunião") {
                        Text(quote).textSelection(.enabled)
                        if let literal = draft.temporalEvidence, !literal.isEmpty { Text(literal).font(.footnote).foregroundStyle(.secondary) }
                    }
                }
                Section {
                    Text("Somente título, datas e local confirmados serão enviados ao calendário padrão. Áudio e trechos da transcrição não são enviados.")
                        .font(.footnote).foregroundStyle(.secondary)
                    if coordination == nil {
                        Text("Sincronização pausada: a proteção contra duplicações vale apenas neste iPhone.").font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if let error { Section { Text(error).foregroundStyle(.red) } }
                if let historyError = service.historyError { Section { Text(historyError).foregroundStyle(.red) } }
                if let notice = service.creationNotice { Section { Text(notice).foregroundStyle(.secondary) } }
                if completed { Section { Label("Evento criado", systemImage: "checkmark.circle") } }
            }
            .disabled(saving || completed)
            .environment(\.timeZone, draft.timeZoneIdentifier.flatMap(TimeZone.init(identifier:)) ?? .current)
            .navigationTitle("Revisar evento")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(completed ? "Concluído" : "Cancelar") { dismiss() }.disabled(saving) }
                ToolbarItem(placement: .confirmationAction) {
                    if !completed {
                        Button(service.hasCalendarAccess ? "Criar evento" : "Autorizar Calendário", systemImage: "checkmark") { Task { await save() } }
                            .buttonStyle(.borderedProminent)
                            .disabled(saving || service.historyError != nil || service.wasHandled(draft.creationKey)
                                || draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || draft.endDate <= draft.startDate
                                || ((draft.usesSuggestedDate || draft.usesSuggestedEnd) && !draft.scheduleReviewed))
                    }
                }
            }
        }
        .interactiveDismissDisabled(saving)
    }

    private func save() async {
        guard !saving, !completed else { return }
        saving = true; error = nil
        defer { saving = false }
        do {
            guard sourceIsCurrent() else { throw MeetingOrganizerCreationError.changed }
            if !service.hasCalendarAccess {
                guard try await service.requestCalendarAccess() else { throw AppleOrganizerError.calendarUnavailable }
                guard sourceIsCurrent() else { throw MeetingOrganizerCreationError.changed }
                // A permissão nunca cria o evento. Exige outra confirmação.
                return
            }
            try await service.saveEvent(draft, coordination: coordination, sourceIsCurrent: sourceIsCurrent)
            completed = true
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// Controles compactos do sistema não comportam data+hora lado a lado em
/// Accessibility XXXL. O valor continua em tamanho acessível e os controles
/// são separados; só o calendário/relógio compacto tem tamanho limitado.
private struct AppleOrganizerDatePicker: View {
    let title: String
    @Binding var selection: Date
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.timeZone) private var timeZone

    var body: some View {
        if textSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.headline)
                Text(displayValue)
                    .font(.body).fixedSize(horizontal: false, vertical: true)
                DatePicker("Data de \(title)", selection: $selection, displayedComponents: .date)
                    .labelsHidden().datePickerStyle(.compact).dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .accessibilityLabel("Data de \(title)")
                DatePicker("Horário de \(title)", selection: $selection, displayedComponents: .hourAndMinute)
                    .labelsHidden().datePickerStyle(.compact).dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .accessibilityLabel("Horário de \(title)")
            }
        } else { DatePicker(title, selection: $selection) }
    }
    private var displayValue: String {
        var style = Date.FormatStyle(date: .abbreviated, time: .shortened)
        style.timeZone = timeZone
        return selection.formatted(style)
    }
}
#endif
