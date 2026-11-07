import Foundation
import CryptoKit

/// Identidade da sugestão original, não do rascunho editado nem da execução
/// da IA. Os recibos não contêm títulos, citações ou identificadores EventKit.
nonisolated enum MeetingOrganizerIdentity {
    static func key(recordingID: UUID, intent: MeetingOrganizerIntent, quote: String?, title: String,
                    sourceTimestamp: TimeInterval?, assignee: String?, dateText: String?,
                    startTimeText: String?, endTimeText: String?, location: String?) -> String {
        func normalized(_ value: String?) -> String {
            (value ?? "").folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "pt_BR"))
                .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        // IDs regenerados não mudam a chave de uma mesma ação textual. O
        // título também participa: uma citação pode conter duas tarefas.
        // Não promete detectar toda paráfrase nem reconstruir recibos legados.
        let evidence = normalized(quote).isEmpty ? normalized(title) : normalized(quote)
        let anchor = sourceTimestamp.flatMap { $0.isFinite && $0 >= 0 ? String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), $0) : nil } ?? "unknown"
        let parts = ["organizer-v1", recordingID.uuidString.lowercased(), intent.rawValue, normalized(title), evidence, anchor,
                     normalized(assignee), normalized(dateText), normalized(startTimeText), normalized(endTimeText), normalized(location)]
        // JSON evita colisões de separadores presentes no texto da reunião.
        let data = (try? JSONEncoder().encode(parts)) ?? Data()
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

nonisolated struct MeetingOrganizerCreationClaim: Codable, Equatable, Sendable {
    let recordingID: UUID
    let token: UUID
    let keys: [String]
}

nonisolated enum MeetingOrganizerCreationOutcome: String, Codable, Sendable { case created, cancelled, uncertain }

nonisolated protocol MeetingOrganizerCloudCoordinating: Sendable {
    func reserve(recordingID: UUID, keys: [String]) async throws -> MeetingOrganizerCreationClaim
    func finish(_ claim: MeetingOrganizerCreationClaim, outcome: MeetingOrganizerCreationOutcome) async throws
}

nonisolated enum MeetingOrganizerCreationError: LocalizedError {
    case alreadyHandled, unavailable, invalid, changed
    var errorDescription: String? {
        switch self {
        case .alreadyHandled: "Este item já foi criado ou está reservado em um aparelho. Confira o app Apple antes de tentar novamente."
        case .unavailable: "Sincronize a reunião antes de criar este item. Não foi possível conferir o histórico entre os aparelhos; nada novo foi criado."
        case .invalid: "Não foi possível validar o histórico de criações. Nenhum item será criado para evitar duplicações."
        case .changed: "A reunião ou a análise mudou. Feche esta revisão e abra as sugestões atuais."
        }
    }
}

nonisolated struct MeetingAnalysisContext: Codable, Equatable, Sendable {
    let recordedAt: Date
    let timeZoneIdentifier: String
    var isValid: Bool { recordedAt.timeIntervalSince1970.isFinite && TimeZone(identifier: timeZoneIdentifier) != nil }
}

nonisolated enum MeetingOrganizerIntent: String, Codable, Sendable { case none, task, event }

/// Somente evidência textual e contexto da captura. Sem contatos, EventKit IDs
/// ou perfis acústicos. Campos opcionais mantêm payloads antigos legíveis.
nonisolated struct MeetingOrganizerMetadata: Codable, Equatable, Sendable {
    var schemaVersion = 1
    let intent: MeetingOrganizerIntent
    let quote: String
    let dateText: String?
    let startTimeText: String?
    let endTimeText: String?
    let location: String?
    let context: MeetingAnalysisContext?

    var isValid: Bool {
        schemaVersion == 1 && !quote.isEmpty && quote.count <= 4_000
            && [dateText, startTimeText, endTimeText, location].allSatisfy {
                $0.map { !$0.isEmpty && $0.count <= 300 && quote.localizedCaseInsensitiveContains($0) } ?? true
            } && (context?.isValid ?? true)
            && (intent != .none || [dateText, startTimeText, endTimeText, location].allSatisfy { $0 == nil })
    }

    func matchesEvidence(timestamp: TimeInterval?, entries: [MeetingAnalysisPrompt.Entry]) -> Bool {
        guard isValid else { return false }
        guard let match = MeetingAnalysisPrompt.match(quote: quote, claimedTimestamp: timestamp, entries: entries) else { return false }
        switch (timestamp, match.timestamp) {
        case let (left?, right?): return abs(left - right) < 0.001
        case (nil, nil): return true
        default: return false
        }
    }

    static func make(intent: String, kind: String, quote: String, dateText: String?,
                     startTimeText: String?, endTimeText: String?, location: String?,
                     context: MeetingAnalysisContext?) -> Self {
        let supported: MeetingOrganizerIntent
        if ["actionItem", "followUp", "decision"].contains(kind),
           MeetingAnalysisPrompt.permitsFutureSuggestion(quote) {
            let proposed = MeetingOrganizerIntent(rawValue: intent) ?? .none
            // Barreira lexical conservadora, não certificação semântica.
            // Um classificador real confundiu "envie o contrato amanhã" com
            // evento. Na dúvida não converte em tarefa nem cria compromisso.
            supported = proposed == .event && !supportsEventEvidence(quote) ? .none : proposed
        } else { supported = .none }
        func literal(_ value: String?) -> String? {
            guard supported != .none, let value else { return nil }
            let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return !text.isEmpty && text.count <= 300 && quote.localizedCaseInsensitiveContains(text) ? text : nil
        }
        return .init(intent: supported, quote: quote, dateText: literal(dateText), startTimeText: literal(startTimeText),
            endTimeText: literal(endTimeText), location: literal(location), context: context?.isValid == true ? context : nil)
    }

    private static func supportsEventEvidence(_ quote: String) -> Bool {
        let value = quote.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "pt_BR"))
        guard value.range(of: #"\b(reuniao|encontro|consulta|visita|ligacao|chamada|call|videoconferencia|almoco|jantar|entrevista|workshop|treinamento|evento)\b"#,
            options: .regularExpression) != nil else { return false }
        // Uma tarefa de envio/preparo com prazo não vira evento só por
        // mencionar a reunião para a qual o material será preparado.
        return value.range(of: #"\b(enviar|envie|enviara|encaminhar|encaminhe|mandar|mande|entregar|entregue|preparar|prepare|elaborar|atualizar|corrigir|comprar|cotar|pagar|publicar|implementar|emitir|assinar|redigir|baixar|gerar)\b"#,
            options: .regularExpression) == nil
    }
}

nonisolated struct MeetingOrganizerTiming: Equatable, Sendable {
    let start: Date?
    let end: Date?
    let requiresDateReview: Bool
    let requiresEndReview: Bool
}

nonisolated enum MeetingOrganizerDatePolicy {
    /// Sem Date.now/Calendar.current: reprocessar noutro dia ou aparelho não
    /// muda o significado de "amanhã". Formatos incertos permanecem sem data.
    static func resolve(_ value: MeetingOrganizerMetadata) -> MeetingOrganizerTiming {
        let unresolved = MeetingOrganizerTiming(start: nil, end: nil, requiresDateReview: true, requiresEndReview: true)
        guard value.isValid, let context = value.context, let zone = TimeZone(identifier: context.timeZoneIdentifier),
              let dateText = value.dateText else { return unresolved }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let base = calendar.startOfDay(for: context.recordedAt)
        let rawDate = fold(dateText)
        let normalized = rawDate.replacingOccurrences(of: #"^(?:ate\s+)?(?:(?:o\s+)?dia\s+|(?:na|no|em)\s+)?"#, with: "", options: .regularExpression)
        var day: Date?
        var ambiguous = false
        switch normalized {
        case "hoje": day = base
        case "amanha": day = calendar.date(byAdding: .day, value: 1, to: base)
        case "depois de amanha": day = calendar.date(byAdding: .day, value: 2, to: base)
        default:
            if let offset = relativeDays(rawDate) {
                day = calendar.date(byAdding: .day, value: offset, to: base)
            } else if let pieces = numericDate(normalized, year: calendar.component(.year, from: base)) ?? namedDate(normalized, year: calendar.component(.year, from: base)) {
                var parts = DateComponents(year: pieces.0, month: pieces.1, day: pieces.2, hour: 12)
                parts.timeZone = zone
                if let candidate = calendar.date(from: parts), calendar.component(.year, from: candidate) == pieces.0,
                   calendar.component(.month, from: candidate) == pieces.1, calendar.component(.day, from: candidate) == pieces.2 {
                    day = calendar.startOfDay(for: candidate)
                }
                ambiguous = pieces.3
            } else {
                let weekdays = ["domingo": 1, "segunda": 2, "terca": 3, "quarta": 4, "quinta": 5, "sexta": 6, "sabado": 7]
                let name = normalized.replacingOccurrences(of: #"^(?:proxima|nesta|nessa|esta|essa)\s+"#, with: "", options: .regularExpression)
                    .replacingOccurrences(of: #"\s+que vem$"#, with: "", options: .regularExpression)
                    .replacingOccurrences(of: "-feira", with: "")
                if let target = weekdays[name] {
                    var delta = (target - calendar.component(.weekday, from: base) + 7) % 7
                    if delta == 0 && (normalized.hasPrefix("proxima ") || normalized.hasSuffix("que vem")) { delta = 7 }
                    day = calendar.date(byAdding: .day, value: delta, to: base)
                    ambiguous = true // A semana pretendida precisa de confirmação.
                }
            }
        }
        guard let day else { return unresolved }
        let time = value.startTimeText.flatMap(parseTime)
        guard let start = strictDate(day: day, hour: time?.0 ?? 9, minute: time?.1 ?? 0, calendar: calendar) else { return unresolved }
        // Sem início reconhecido não confirma um término em relação a um
        // horário de revisão. Tampouco confirma o término de um dia ambíguo.
        let explicitEnd = time == nil ? nil : value.endTimeText.flatMap(parseTime).flatMap {
            strictDate(day: day, hour: $0.0, minute: $0.1, calendar: calendar)
        }.flatMap { $0 > start ? $0 : nil }
        return .init(start: start, end: explicitEnd,
            requiresDateReview: ambiguous || time == nil, requiresEndReview: ambiguous || explicitEnd == nil)
    }

    private static func strictDate(day: Date, hour: Int, minute: Int, calendar: Calendar) -> Date? {
        var parts = calendar.dateComponents([.year, .month, .day], from: day)
        parts.hour = hour; parts.minute = minute; parts.second = 0
        guard let date = calendar.date(from: parts),
              calendar.component(.hour, from: date) == hour, calendar.component(.minute, from: date) == minute,
              calendar.isDate(date, inSameDayAs: day) else { return nil }
        // Hora repetida na mudança de horário de verão é deliberadamente ambígua.
        let first = calendar.nextDate(after: day.addingTimeInterval(-1), matching: parts, matchingPolicy: .strict, repeatedTimePolicy: .first)
        let last = calendar.nextDate(after: day.addingTimeInterval(-1), matching: parts, matchingPolicy: .strict, repeatedTimePolicy: .last)
        guard first == last else { return nil }
        return date
    }

    private static func numericDate(_ text: String, year: Int) -> (Int, Int, Int, Bool)? {
        let iso = text.split(separator: "-").compactMap { Int($0) }
        if text.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil,
           iso.count == 3, iso[0] >= 1_900, iso[0] <= 2_200 { return (iso[0], iso[1], iso[2], false) }
        let local = text.split(separator: "/").compactMap { Int($0) }
        if text.range(of: #"^\d{1,2}/\d{1,2}/\d{4}$"#, options: .regularExpression) != nil,
           local.count == 3, local[2] >= 1_900, local[2] <= 2_200 { return (local[2], local[1], local[0], false) }
        if text.range(of: #"^\d{1,2}/\d{1,2}$"#, options: .regularExpression) != nil,
           local.count == 2 { return (year, local[1], local[0], true) }
        return nil
    }

    private static func parseTime(_ value: String) -> (Int, Int)? {
        let text = fold(value)
        if ["meio-dia", "meio dia", "ao meio-dia", "as doze horas"].contains(text) { return (12, 0) }
        if ["meia-noite", "meia noite", "a meia-noite"].contains(text) { return (0, 0) }
        let period: Int? = text.hasSuffix("da tarde") || text.hasSuffix("da noite") ? 12 : (text.hasSuffix("da manha") ? 0 : nil)
        let clockText = text.replacingOccurrences(of: #"\s+da\s+(?:manha|tarde|noite)$"#, with: "", options: .regularExpression)
        func qualifiedHour(_ hour: Int) -> Int? {
            guard let period else { return hour }
            guard (1...12).contains(hour) else { return nil }
            // "Doze da manhã/noite" pode significar meio-dia ou meia-noite.
            // Só a forma explícita meio-dia/meia-noite resolve essa ambiguidade.
            if hour == 12 && !text.hasSuffix("da tarde") { return nil }
            return hour % 12 + period
        }
        let pattern = #"^(?:as\s+)?(\d{1,2})(?:(?:h|:)(\d{0,2}))?\s*(?:horas?)?$"#
        if let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: clockText, range: NSRange(clockText.startIndex..., in: clockText)),
              let hours = Range(match.range(at: 1), in: clockText), let hour = Int(clockText[hours]), (0...23).contains(hour),
              clockText.contains("h") || clockText.contains(":") || period != nil {
            let digits = Range(match.range(at: 2), in: clockText).map { String(clockText[$0]) } ?? ""
            guard !clockText.contains(":") || digits.count == 2,
                  let resolvedHour = qualifiedHour(hour) else { return nil }
            let minute = Int(digits) ?? 0
            return (0...59).contains(minute) ? (resolvedHour, minute) : nil
        }
        // Formas faladas são interpretadas por regras pequenas e exatas,
        // nunca por estimativa do LLM nem pela data do processamento.
        let body = text.replacingOccurrences(of: #"^(?:as|a)\s+"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s+da\s+(?:manha|tarde|noite)$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: " horas", with: "").replacingOccurrences(of: " hora", with: "")
        let units = ["zero": 0, "uma": 1, "um": 1, "duas": 2, "dois": 2, "tres": 3, "quatro": 4, "cinco": 5,
                     "seis": 6, "sete": 7, "oito": 8, "nove": 9, "dez": 10, "onze": 11, "doze": 12, "treze": 13,
                     "catorze": 14, "quatorze": 14, "quinze": 15, "dezesseis": 16, "dezessete": 17, "dezoito": 18, "dezenove": 19]
        func number(_ raw: String) -> Int? {
            if let integer = Int(raw) { return integer }
            if let unit = units[raw] { return unit }
            let pieces = raw.components(separatedBy: " e ")
            let tens = ["vinte": 20, "trinta": 30, "quarenta": 40, "cinquenta": 50]
            guard let first = pieces.first, let ten = tens[first] else { return nil }
            if pieces.count == 1 { return ten }
            guard pieces.count == 2, let unit = units[pieces[1]], (1...9).contains(unit) else { return nil }
            return ten + unit
        }
        // "Vinte e uma horas" é 21:00, não 20:01. Só damos precedência
        // ao numeral inteiro quando a fala explicita hora ou período.
        if let hour = number(body), (0...23).contains(hour), text.contains("hora") || period != nil {
            guard let resolvedHour = qualifiedHour(hour) else { return nil }
            return (resolvedHour, 0)
        }
        let until = body.components(separatedBy: " para as ")
        if until.count == 2, let target = number(until[1]), (0...23).contains(target),
           let hour = qualifiedHour(target) {
            let minutes = until[0] == "um quarto" ? 15 : number(until[0])
            if let minutes, (1...59).contains(minutes), period != nil || target >= 13 {
                let total = (hour * 60 - minutes + 24 * 60) % (24 * 60)
                return (total / 60, total % 60)
            }
        }
        for (phrase, minute) in [(" e um quarto", 15), (" e tres quartos", 45)] {
            if body.hasSuffix(phrase), let hour = number(String(body.dropLast(phrase.count))),
               (0...23).contains(hour), period != nil || hour >= 13,
               let resolved = qualifiedHour(hour) { return (resolved, minute) }
        }
        for divider in [" e meia", " e "] {
            let pieces = body.components(separatedBy: divider)
            guard pieces.count == 2, let hour = number(pieces[0]) else { continue }
            let minute = divider == " e meia" && pieces[1].isEmpty ? 30 : number(pieces[1])
            guard let minute, (0...59).contains(minute) else { continue }
            if (0...23).contains(hour), let resolvedHour = qualifiedHour(hour) { return (resolvedHour, minute) }
        }
        return nil
    }

    private static func dayNumber(_ text: String) -> Int? {
        if let number = Int(text), (1...31).contains(number) { return number }
        let numbers = ["primeiro": 1, "um": 1, "uma": 1, "dois": 2, "duas": 2,
            "tres": 3, "quatro": 4, "cinco": 5, "seis": 6, "sete": 7, "oito": 8,
            "nove": 9, "dez": 10, "onze": 11, "doze": 12, "treze": 13,
            "catorze": 14, "quatorze": 14, "quinze": 15, "dezesseis": 16,
            "dezessete": 17, "dezoito": 18, "dezenove": 19, "vinte": 20,
            "trinta": 30, "trinta e um": 31]
        if let number = numbers[text] { return number }
        let parts = text.components(separatedBy: " e ")
        if parts.count == 2, parts[0] == "vinte", let unit = numbers[parts[1]], (1...9).contains(unit) { return 20 + unit }
        return nil
    }

    private static func relativeDays(_ text: String) -> Int? {
        guard let regex = try? NSRegularExpression(pattern: #"^(?:daqui a|em) (.+) (dias?|semanas?)$"#),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let countRange = Range(match.range(at: 1), in: text),
              let unitRange = Range(match.range(at: 2), in: text) else { return nil }
        let raw = String(text[countRange])
        guard let count = Int(raw) ?? dayNumber(raw), (1...90).contains(count) else { return nil }
        let offset = count * (text[unitRange].hasPrefix("semana") ? 7 : 1)
        return offset <= 365 ? offset : nil
    }

    private static func namedDate(_ text: String, year: Int) -> (Int, Int, Int, Bool)? {
        let months = ["janeiro": 1, "fevereiro": 2, "marco": 3, "abril": 4, "maio": 5, "junho": 6,
                      "julho": 7, "agosto": 8, "setembro": 9, "outubro": 10, "novembro": 11, "dezembro": 12]
        let parts = text.components(separatedBy: " de ")
        guard (2...3).contains(parts.count), let day = dayNumber(parts[0]), let month = months[parts[1]] else { return nil }
        if parts.count == 2 { return (year, month, day, true) }
        guard let explicitYear = Int(parts[2]), (1_900...2_200).contains(explicitYear) else { return nil }
        return (explicitYear, month, day, false)
    }

    private static func fold(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "pt_BR"))
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
