import EventKit
import Foundation
import Observation

nonisolated enum MacOrganizerKind: String, Codable, Sendable {
    case reminders, events
    var title: String { self == .reminders ? "Lembretes" : "Calendário" }
}

nonisolated struct MacOrganizerDraft: Identifiable, Equatable, Sendable {
    let id: UUID // Identidade do item da análise, não um ID novo a cada abertura.
    var title: String
    var start: Date
    var end: Date
    let usesSuggestedDate: Bool
    var selected = true
    var location: String? = nil
    var timeZoneIdentifier: String? = nil
    var temporalEvidence: String? = nil
    var usesSuggestedEnd = true
    var evidenceQuote: String? = nil
    var sourceTimestamp: TimeInterval? = nil
    var assignee: String? = nil
    var includeDueDate = true
    /// Identidade da evidência original. Edições na revisão não a alteram.
    var receiptKey: String? = nil
    /// Datas de apoio não viram compromissos só porque a tela foi aberta.
    var scheduleReviewed = false

    var requiresScheduleReview: Bool { (includeDueDate && usesSuggestedDate) || usesSuggestedEnd }

    var evidenceTimeLabel: String? {
        guard let sourceTimestamp, sourceTimestamp.isFinite, sourceTimestamp >= 0,
              sourceTimestamp <= 365 * 24 * 3_600 else { return nil }
        let seconds = Int(sourceTimestamp.rounded(.down))
        if seconds >= 3_600 {
            return String(format: "%d:%02d:%02d", seconds / 3_600, (seconds / 60) % 60, seconds % 60)
        }
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

nonisolated struct MacOrganizerRequest: Identifiable, Equatable, Sendable {
    let recordingID: UUID
    let analysisID: UUID
    let kind: MacOrganizerKind
    var drafts: [MacOrganizerDraft]
    var id: String { "\(analysisID)-\(kind.rawValue)" }

    func key(for item: MacOrganizerDraft) -> String {
        item.receiptKey ?? legacyKey(for: item)
    }

    func legacyKey(for item: MacOrganizerDraft) -> String {
        "\(recordingID.uuidString)/\(analysisID.uuidString)/\(kind.rawValue)/\(item.id.uuidString)"
    }

    func receiptKeys(for item: MacOrganizerDraft) -> Set<String> { [key(for: item), legacyKey(for: item)] }

    static func make(envelope: CloudRecordingEnvelope, transcript: CloudTranscript,
                     analysis: CloudMeetingAnalysis, kind: MacOrganizerKind, now: Date = .now) -> Self? {
        guard analysis.isValid(for: transcript, duration: envelope.duration) else { return nil }
        let sources = analysis.items.compactMap { item -> AppleOrganizerSuggestionSource? in
            guard let kind = AnalysisItemKind(rawValue: item.kind) else { return nil }
            return .init(id: item.id, kind: kind, text: item.text, dueDate: item.dueDate, organizer: item.organizer,
                sourceTimestamp: item.sourceTimestamp, assignee: item.assignee)
        }
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: now)) ?? now
        let defaultDate = Calendar.current.date(byAdding: .hour, value: 9, to: tomorrow) ?? tomorrow
        let suggestions = kind == .reminders
            ? AppleOrganizerSuggestionPolicy.reminderSuggestions(from: sources, defaultDate: defaultDate)
            : AppleOrganizerSuggestionPolicy.calendarSuggestions(from: sources, defaultStartDate: defaultDate)
        guard !suggestions.isEmpty else { return nil }
        var seen = Set<String>()
        return Self(recordingID: envelope.id, analysisID: analysis.id, kind: kind,
            drafts: suggestions.compactMap { suggestion in
                let item = analysis.items.first { $0.id == suggestion.id }
                let key = MeetingOrganizerIdentity.key(recordingID: envelope.id,
                    intent: kind == .reminders ? .task : .event, quote: item?.organizer?.quote,
                    title: suggestion.title, sourceTimestamp: item?.sourceTimestamp, assignee: item?.assignee,
                    dateText: item?.organizer?.dateText, startTimeText: item?.organizer?.startTimeText,
                    endTimeText: item?.organizer?.endTimeText, location: item?.organizer?.location)
                guard seen.insert(key).inserted else { return nil }
                return .init(id: suggestion.id, title: suggestion.title, start: suggestion.scheduledDate,
                    end: suggestion.endDate ?? suggestion.scheduledDate.addingTimeInterval(3_600), usesSuggestedDate: suggestion.usesSuggestedDate,
                    location: suggestion.location, timeZoneIdentifier: suggestion.timeZoneIdentifier,
                    temporalEvidence: suggestion.temporalEvidence, usesSuggestedEnd: kind == .events && suggestion.usesSuggestedEnd,
                    evidenceQuote: item?.organizer?.quote, sourceTimestamp: item?.sourceTimestamp, assignee: item?.assignee,
                    includeDueDate: kind == .events || !suggestion.usesSuggestedDate, receiptKey: key)
            })
    }

    static func isValid(_ drafts: [MacOrganizerDraft], kind: MacOrganizerKind) -> Bool {
        !drafts.isEmpty && drafts.count <= 100 && Set(drafts.map(\.id)).count == drafts.count
            && drafts.allSatisfy {
                !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.title.count <= 1_000
                    && $0.start.timeIntervalSince1970.isFinite && $0.end.timeIntervalSince1970.isFinite
                    && ($0.location.map { $0.count <= 1_000 } ?? true)
                    && ($0.timeZoneIdentifier.map { TimeZone(identifier: $0) != nil } ?? true)
                    && (kind == .reminders || $0.end > $0.start)
            }
    }

    static func isReady(_ drafts: [MacOrganizerDraft], kind: MacOrganizerKind) -> Bool {
        isValid(drafts, kind: kind) && drafts.allSatisfy { !$0.requiresScheduleReview || $0.scheduleReviewed }
    }
}

nonisolated struct MacReminderList: Identifiable, Sendable {
    let id: String
    let title: String
}

@MainActor protocol MacOrganizerWriting {
    func requestAccess(_ kind: MacOrganizerKind) async throws -> Bool
    func lists() -> [MacReminderList]
    func write(_ drafts: [MacOrganizerDraft], kind: MacOrganizerKind, listID: String?) throws -> [String]
}

@MainActor final class MacEventKitWriter: MacOrganizerWriting {
    private let store = EKEventStore()

    func requestAccess(_ kind: MacOrganizerKind) async throws -> Bool {
        if kind == .reminders { return try await store.requestFullAccessToReminders() }
        return try await store.requestWriteOnlyAccessToEvents()
    }

    func lists() -> [MacReminderList] {
        guard EKEventStore.authorizationStatus(for: .reminder) == .fullAccess else { return [] }
        return store.calendars(for: .reminder).filter(\.allowsContentModifications)
            .map { .init(id: $0.calendarIdentifier, title: $0.title) }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    func write(_ drafts: [MacOrganizerDraft], kind: MacOrganizerKind, listID: String?) throws -> [String] {
        guard MacOrganizerRequest.isValid(drafts, kind: kind) else { throw MacOrganizerError.invalidDraft }
        var identifiers: [() -> String] = []
        do {
            if kind == .reminders {
                guard EKEventStore.authorizationStatus(for: .reminder) == .fullAccess,
                      let listID, let list = store.calendar(withIdentifier: listID), list.allowsContentModifications else {
                    throw MacOrganizerError.permissionOrList
                }
                for draft in drafts {
                    let item = EKReminder(eventStore: store)
                    item.title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    item.calendar = list
                    if draft.includeDueDate {
                        var calendar = Calendar(identifier: .gregorian)
                        calendar.timeZone = draft.timeZoneIdentifier.flatMap(TimeZone.init(identifier:)) ?? .current
                        let components = calendar.dateComponents([.calendar, .timeZone, .year, .month, .day, .hour, .minute], from: draft.start)
                        item.startDateComponents = components
                        item.dueDateComponents = components
                    }
                    try store.save(item, commit: false)
                    identifiers.append { item.calendarItemIdentifier }
                }
            } else {
                let status = EKEventStore.authorizationStatus(for: .event)
                guard status == .writeOnly || status == .fullAccess,
                      let calendar = store.defaultCalendarForNewEvents else { throw MacOrganizerError.permissionOrList }
                for draft in drafts {
                    let item = EKEvent(eventStore: store)
                    item.title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    item.calendar = calendar
                    item.startDate = draft.start
                    item.endDate = draft.end
                    item.location = draft.location
                    item.timeZone = draft.timeZoneIdentifier.flatMap(TimeZone.init(identifier:))
                    try store.save(item, span: .thisEvent, commit: false)
                    identifiers.append { item.calendarItemIdentifier }
                }
            }
            try store.commit()
            return identifiers.map { $0() }
        } catch {
            store.reset()
            throw error
        }
    }
}

nonisolated enum MacOrganizerError: LocalizedError {
    case invalidDraft, permissionOrList, staleSource, alreadyHandled
    var errorDescription: String? {
        switch self {
        case .invalidDraft: "Revise os títulos e confirme as datas provisórias. O fim do evento deve ser posterior ao início."
        case .permissionOrList: "Autorize o acesso nos Ajustes do Sistema e escolha uma lista editável. Para eventos, configure um calendário padrão no Calendário."
        case .staleSource: "A reunião ou a análise mudou. Feche esta revisão e abra as sugestões atuais."
        case .alreadyHandled: "Estes itens já foram enviados ou estão aguardando conferência. Verifique o app Apple para evitar duplicações."
        }
    }
}

/// Antes de escrever fora do app, reserva as chaves em disco. Se o processo
/// cair entre o commit EventKit e a confirmação local, não repete a criação.
/// Uma reserva ambígua exige conferência humana; não promete exactly-once.
@MainActor @Observable final class MacOrganizerService {
    private let writer: any MacOrganizerWriting
    private let rootOverride: URL?
    private(set) var busy = false
    private(set) var receipts: [String: String] = [:]
    private(set) var error: String?
    private(set) var creationNotice: String?

    init(writer: any MacOrganizerWriting = MacEventKitWriter(), root: URL? = nil) {
        self.writer = writer
        self.rootOverride = root
        do {
            let url = try receiptURL()
            if FileManager.default.fileExists(atPath: url.path) {
                receipts = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: url))
            }
        } catch { self.error = "Não foi possível ler o histórico de envios. Nenhum item será criado até recuperar esse histórico." }
    }

    func wasHandled(_ item: MacOrganizerDraft, in request: MacOrganizerRequest) -> Bool {
        request.receiptKeys(for: item).contains { receipts[$0] != nil }
    }
    func requestAccess(_ kind: MacOrganizerKind) async throws -> Bool { try await writer.requestAccess(kind) }
    func reminderLists() -> [MacReminderList] { writer.lists() }

    func create(_ request: MacOrganizerRequest, listID: String?, sourceIsCurrent: () -> Bool) throws -> Int {
        guard !busy, error == nil else { throw MacOrganizerError.alreadyHandled }
        busy = true
        creationNotice = nil
        defer { busy = false }
        return try performCreate(request, listID: listID, sourceIsCurrent: sourceIsCurrent)
    }

    /// Quando o iCloud está habilitado, a reserva compartilhada deve existir
    /// antes de EventKit. Se a rede não confirma a reserva, não há escrita.
    /// Em falha ambígua preservamos o bloqueio: não prometemos exactly-once.
    func createWithCoordination(_ request: MacOrganizerRequest, listID: String?,
                                coordination: (any MeetingOrganizerCloudCoordinating)?,
                                sourceIsCurrent: () -> Bool) async throws -> Int {
        guard !busy, error == nil else { throw MacOrganizerError.alreadyHandled }
        try Task.checkCancellation()
        guard let coordination else { return try create(request, listID: listID, sourceIsCurrent: sourceIsCurrent) }
        busy = true
        creationNotice = nil
        defer { busy = false }
        let drafts = try preflight(request, sourceIsCurrent: sourceIsCurrent)
        let keys = drafts.map { request.key(for: $0) }
        let claim = try await coordination.reserve(recordingID: request.recordingID, keys: keys)
        guard claim.recordingID == request.recordingID, claim.keys.count == keys.count,
              Set(claim.keys) == Set(keys) else {
            try? await coordination.finish(claim, outcome: .uncertain)
            throw MeetingOrganizerCreationError.invalid
        }
        var attemptedWrite = false
        let count: Int
        do {
            // Fonte e histórico local são conferidos novamente após a rede.
            try Task.checkCancellation()
            count = try performCreate(request, listID: listID, sourceIsCurrent: sourceIsCurrent,
                willWrite: { attemptedWrite = true })
        } catch {
            let outcome: MeetingOrganizerCreationOutcome
            if let failure = error as? MacOrganizerError {
                switch failure {
                case .invalidDraft, .permissionOrList, .staleSource: outcome = .cancelled
                case .alreadyHandled: outcome = .uncertain
                }
            } else { outcome = attemptedWrite ? .uncertain : .cancelled }
            try? await coordination.finish(claim, outcome: outcome)
            throw error
        }
        do { try await coordination.finish(claim, outcome: .created) }
        catch {
            // EventKit já confirmou. Não mostramos "falhou" nem oferecemos
            // recriar: a reserva no iCloud permanece e impede a repetição.
            creationNotice = "Os itens foram criados. A confirmação entre aparelhos está pendente; não os crie novamente."
        }
        return count
    }

    private func preflight(_ request: MacOrganizerRequest, sourceIsCurrent: () -> Bool) throws -> [MacOrganizerDraft] {
        guard sourceIsCurrent() else { throw MacOrganizerError.staleSource }
        // Outra janela pode ter enviado os mesmos itens desde a abertura
        // desta revisão. Releitura síncrona antes da reserva evita repetição.
        let url = try receiptURL()
        if FileManager.default.fileExists(atPath: url.path) {
            receipts = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: url))
        }
        let drafts = request.drafts.filter(\.selected)
        guard MacOrganizerRequest.isReady(drafts, kind: request.kind) else { throw MacOrganizerError.invalidDraft }
        guard Set(drafts.map { request.key(for: $0) }).count == drafts.count else { throw MacOrganizerError.alreadyHandled }
        guard !drafts.contains(where: { wasHandled($0, in: request) }) else { throw MacOrganizerError.alreadyHandled }
        return drafts
    }

    private func performCreate(_ request: MacOrganizerRequest, listID: String?, sourceIsCurrent: () -> Bool,
                               willWrite: () -> Void = {}) throws -> Int {
        let drafts = try preflight(request, sourceIsCurrent: sourceIsCurrent)
        var next = receipts
        for item in drafts {
            for key in request.receiptKeys(for: item) { next[key] = "reserved" }
        }
        try persist(next) // Falha em disco impede qualquer gravação externa.
        receipts = next
        do {
            willWrite()
            let ids = try writer.write(drafts, kind: request.kind, listID: listID)
            guard ids.count == drafts.count else { throw MacOrganizerError.alreadyHandled }
            for (item, id) in zip(drafts, ids) {
                for key in request.receiptKeys(for: item) { next[key] = id }
            }
            try persist(next)
            receipts = next
            return ids.count
        } catch {
            if let known = error as? MacOrganizerError {
                switch known {
                case .permissionOrList, .invalidDraft:
                    // Estes erros são emitidos pelo writer antes de preparar
                    // qualquer mutação. Uma nova autorização pode tentar de
                    // novo sem a reserva ambígua de um commit externo.
                    var restored = receipts
                    for item in drafts {
                        for key in request.receiptKeys(for: item) { restored.removeValue(forKey: key) }
                    }
                    try persist(restored)
                    receipts = restored
                default: break
                }
            }
            // Conserva a reserva mesmo em falha ambígua. Nunca tenta de novo
            // sozinho nem usa a API para ler os eventos/lembretes da pessoa.
            throw error
        }
    }

    private func receiptURL() throws -> URL {
        let root = try rootOverride ?? FileManager.default.url(for: .applicationSupportDirectory,
            in: .userDomainMask, appropriateFor: nil, create: true).appendingPathComponent("Prometheus/Organizer", isDirectory: true)
        return root.appendingPathComponent("receipts-v1.json")
    }
    private func persist(_ value: [String: String]) throws {
        let url = try receiptURL()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(value).write(to: url, options: .atomic)
    }
}
