import Foundation

@main struct OrganizerDateChecks {
    static func main() throws {
        let formatter = ISO8601DateFormatter()
        let captured = formatter.date(from: "2026-12-30T13:00:00Z")!
        func timing(_ day: String, _ clock: String? = "às 15h", end: String? = nil, zone: String = "America/Sao_Paulo") -> MeetingOrganizerTiming {
            let quote = ["Combinamos reunião", day, clock, end].compactMap { $0 }.joined(separator: " ")
            return MeetingOrganizerDatePolicy.resolve(.make(intent: "event", kind: "followUp", quote: quote,
                dateText: day, startTimeText: clock, endTimeText: end, location: nil,
                context: .init(recordedAt: captured, timeZoneIdentifier: zone)))
        }
        func require(_ condition: Bool, _ name: String) throws {
            if !condition { throw Failure(name: name) }
        }
        for (text, expected) in [("daqui a dois dias", "2027-01-01T18:00:00Z"),
                                  ("em uma semana", "2027-01-06T18:00:00Z"),
                                  ("daqui a duas semanas", "2027-01-13T18:00:00Z"),
                                  ("até o dia quinze de janeiro de 2027", "2027-01-15T18:00:00Z"),
                                  ("vinte e dois de fevereiro de 2027", "2027-02-22T18:00:00Z"),
                                  ("primeiro de março de 2027", "2027-03-01T18:00:00Z"),
                                  ("daqui  a  2  dias", "2027-01-01T18:00:00Z")] {
            let value = timing(text)
            try require(value.start == formatter.date(from: expected) && !value.requiresDateReview, "relative/named date: \(text)")
        }
        for (clock, expected) in [("às três e um quarto da tarde", "2026-12-31T18:15:00Z"),
                                  ("um quarto para as três da tarde", "2026-12-31T17:45:00Z"),
                                  ("quinze para as vinte horas", "2026-12-31T22:45:00Z"),
                                  ("às três e três quartos da tarde", "2026-12-31T18:45:00Z")] {
            try require(timing("amanhã", clock).start == formatter.date(from: expected), "spoken clock: \(clock)")
        }
        for text in ["em dois dias úteis", "daqui a alguns dias", "daqui a zero dias", "daqui a -1 dias",
                     "daqui a 999 dias", "amanhã ou sexta", "no próximo mês", "trinta e um de fevereiro de 2027"] {
            try require(timing(text).start == nil && timing(text).requiresDateReview, "uncertain date: \(text)")
        }
        for text in ["nesta sexta-feira", "sexta que vem", "próxima sexta"] {
            try require(timing(text, end: "às 16h").requiresDateReview && timing(text, end: "às 16h").requiresEndReview, "weekday: \(text)")
        }
        try require(timing("amanhã", "no fim da tarde", end: "às 18h").end == nil, "unknown start confirmed end")
        try require(timing("amanhã", "às 15h", zone: "America/Manaus").start == formatter.date(from: "2026-12-31T19:00:00Z"), "capture timezone")
        try require(timing("amanhã", "às 15h", zone: "unknown").start == nil, "unknown timezone")
        print("PASS: 25 controles temporais pt-BR: datas relativas, virada de ano, meses/dias falados, quartos de hora, ambiguidade e fuso da captura. Sem IA, EventKit ou rede.")
    }
    struct Failure: Error { let name: String }
}
