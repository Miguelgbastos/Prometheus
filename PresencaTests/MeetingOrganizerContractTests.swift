import Foundation
import Testing
@testable import Prometheus

struct MeetingOrganizerContractTests {
    private func context(_ iso: String = "2026-10-23T13:00:00Z", zone: String = "America/Sao_Paulo") -> MeetingAnalysisContext {
        .init(recordedAt: ISO8601DateFormatter().date(from: iso)!, timeZoneIdentifier: zone)
    }
    private func metadata(_ intent: String = "event", date: String = "amanhã", start: String? = "às 15h", end: String? = "às 16h",
                          context: MeetingAnalysisContext? = nil) -> MeetingOrganizerMetadata {
        let quote = ["Combinamos reunião", date, start, end, "na sala azul"].compactMap { $0 }.joined(separator: " ")
        return .make(intent: intent, kind: "followUp", quote: quote, dateText: date,
            startTimeText: start, endTimeText: end, location: "sala azul", context: context)
    }

    @Test func tomorrowUsesRecordingDateAndZoneNotProcessingDay() {
        let value = metadata(context: context())
        let timing = MeetingOrganizerDatePolicy.resolve(value)
        #expect(timing.start == ISO8601DateFormatter().date(from: "2026-10-24T18:00:00Z"))
        #expect(timing.end == ISO8601DateFormatter().date(from: "2026-10-24T19:00:00Z"))
        #expect(!timing.requiresDateReview && !timing.requiresEndReview)
    }

    @Test func unknownZoneOrMissingTimeRequiresReview() {
        #expect(MeetingOrganizerDatePolicy.resolve(metadata()).start == nil)
        let dayOnly = MeetingOrganizerDatePolicy.resolve(metadata(start: nil, end: nil, context: context()))
        #expect(dayOnly.start != nil && dayOnly.requiresDateReview && dayOnly.requiresEndReview)
        #expect(MeetingOrganizerDatePolicy.resolve(metadata(context: context(zone: "unknown"))).start == nil)
    }

    @Test func invalidDatesAndDaylightSavingGapsAreNotNormalizedSilently() {
        #expect(MeetingOrganizerDatePolicy.resolve(metadata(date: "31/02/2026", context: context())).start == nil)
        #expect(MeetingOrganizerDatePolicy.resolve(metadata(date: "1/2/x", context: context())).start == nil)
        let gap = metadata(date: "08/03/2026", start: "às 02:30", end: nil,
            context: context("2026-03-07T12:00:00Z", zone: "America/New_York"))
        #expect(MeetingOrganizerDatePolicy.resolve(gap).start == nil)
        let repeated = metadata(date: "01/11/2026", start: "às 01:30", end: nil,
            context: context("2026-10-31T12:00:00Z", zone: "America/New_York"))
        #expect(MeetingOrganizerDatePolicy.resolve(repeated).start == nil)
    }

    @Test func spokenTimesAndNamedMonthsUseCaptureContext() {
        let value = metadata(date: "26 de outubro de 2026", start: "às quinze horas", end: "às quatro da tarde", context: context())
        let timing = MeetingOrganizerDatePolicy.resolve(value)
        #expect(timing.start == ISO8601DateFormatter().date(from: "2026-10-26T18:00:00Z"))
        #expect(timing.end == ISO8601DateFormatter().date(from: "2026-10-26T19:00:00Z"))
        #expect(!timing.requiresDateReview && !timing.requiresEndReview)
        let half = MeetingOrganizerDatePolicy.resolve(metadata(start: "às três e meia da tarde", end: nil, context: context()))
        #expect(half.start == ISO8601DateFormatter().date(from: "2026-10-24T18:30:00Z"))
        let evening = MeetingOrganizerDatePolicy.resolve(metadata(start: "às vinte e uma horas", end: "às vinte e duas horas", context: context()))
        #expect(evening.start == ISO8601DateFormatter().date(from: "2026-10-25T00:00:00Z"))
        #expect(evening.end == ISO8601DateFormatter().date(from: "2026-10-25T01:00:00Z"))
    }

    @Test func oldAnalysisIsNotTurnedIntoCalendarEventsAndUndatedTasksStayUndated() {
        let source = AppleOrganizerSuggestionSource(id: UUID(), kind: .actionItem, text: "Enviar proposta", dueDate: nil)
        #expect(AppleOrganizerSuggestionPolicy.calendarSuggestions(from: [source], defaultStartDate: .distantPast).isEmpty)
        let suggestions = AppleOrganizerSuggestionPolicy.reminderSuggestions(from: [source], defaultDate: .distantPast)
        let drafts = AppleOrganizerSuggestionPolicy.reminderDrafts(from: suggestions, recordingID: UUID())
        #expect(drafts.first?.includeDueDate == false)
        #expect(drafts.first?.creationKey?.count == 64)
    }

    @Test func numericClockWithPeriodUsesTheExplicitPeriod() {
        let cases = [
            ("às 9h da noite", "2026-10-25T00:00:00Z"),
            ("às 9:30 da noite", "2026-10-25T00:30:00Z"),
            ("às 3h15 da tarde", "2026-10-24T18:15:00Z"),
            ("às 9 da manhã", "2026-10-24T12:00:00Z"),
            ("às 12h da tarde", "2026-10-24T15:00:00Z"),
            ("às 21h", "2026-10-25T00:00:00Z"),
            ("à meia-noite", "2026-10-24T03:00:00Z")
        ]
        for (spoken, expected) in cases {
            let timing = MeetingOrganizerDatePolicy.resolve(metadata(start: spoken, end: nil, context: context()))
            #expect(timing.start == ISO8601DateFormatter().date(from: expected), "\(spoken)")
            #expect(!timing.requiresDateReview, "\(spoken)")
        }
    }

    @Test func ambiguousOrMalformedClockRequiresReviewInsteadOfGuessing() {
        for spoken in ["às 12h da noite", "às doze da manhã", "às doze e meia da noite",
                       "às 15h da tarde", "às 0h da manhã", "às 9:", "às 9:3", "às 9h75 da noite"] {
            let timing = MeetingOrganizerDatePolicy.resolve(metadata(start: spoken, end: spoken, context: context()))
            #expect(timing.requiresDateReview, "\(spoken)")
            #expect(timing.end == nil && timing.requiresEndReview, "\(spoken)")
        }
    }

    @Test func tasksAndEventsDoNotBecomeEachOther() {
        let task = metadata("task", context: context())
        let event = metadata("event", context: context())
        let sources: [AppleOrganizerSuggestionSource] = [
            .init(id: UUID(), kind: .actionItem, text: "Enviar proposta amanhã", dueDate: nil, organizer: task),
            .init(id: UUID(), kind: .followUp, text: "Revisar proposta na reunião", dueDate: nil, organizer: event)
        ]
        let reminders = AppleOrganizerSuggestionPolicy.reminderSuggestions(from: sources, defaultDate: .distantPast)
        let events = AppleOrganizerSuggestionPolicy.calendarSuggestions(from: sources, defaultStartDate: .distantPast)
        #expect(reminders.count == 1 && reminders.first?.id == sources[0].id)
        #expect(events.count == 1 && events.first?.id == sources[1].id)
        #expect(events.first?.location == "sala azul")
        #expect(events.first?.endDate == ISO8601DateFormatter().date(from: "2026-10-24T19:00:00Z"))
    }

    @Test func inventedMetadataIsDroppedAndLegacyPayloadStillDecodes() throws {
        let value = MeetingOrganizerMetadata.make(intent: "event", kind: "decision", quote: "Foi aprovada a proposta.",
            dateText: "amanhã", startTimeText: "15h", endTimeText: nil, location: "sala azul", context: context())
        #expect(value.dateText == nil && value.startTimeText == nil && value.location == nil)
        var object: [String: Any] = ["id": UUID().uuidString, "kind": "actionItem", "text": "Enviar proposta"]
        object["sourceTimestamp"] = 1
        let old = try JSONDecoder().decode(CloudAnalysisItem.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(old.organizer == nil)
        let roundTrip = try JSONDecoder.prometheusCloudDecoder.decode(MeetingOrganizerMetadata.self,
            from: JSONEncoder.prometheusCloudEncoder.encode(metadata(context: context())))
        #expect(roundTrip == metadata(context: context()))
    }

    @Test func eventRequiresMeetingEvidenceAndWorkDeadlineIsNotAnEvent() {
        let work = MeetingOrganizerMetadata.make(intent: "event", kind: "followUp",
            quote: "Ana, envie o contrato amanhã.", dateText: "amanhã", startTimeText: nil, endTimeText: nil, location: nil, context: context())
        #expect(work.intent == .none && work.dateText == nil)
        let invitation = MeetingOrganizerMetadata.make(intent: "event", kind: "actionItem",
            quote: "Envie o convite para a reunião amanhã.", dateText: "amanhã", startTimeText: nil, endTimeText: nil, location: nil, context: context())
        #expect(invitation.intent == .none)
        let meeting = MeetingOrganizerMetadata.make(intent: "event", kind: "followUp",
            quote: "Combinamos reunião sexta. Falta confirmar a sala.", dateText: "sexta", startTimeText: nil, endTimeText: nil, location: nil, context: context())
        #expect(meeting.intent == .event)
    }
    @Test func relativeDaysAndSpokenCalendarDatesAreAnchoredToCapture() {
        for (spoken, expected) in [("daqui a dois dias", "2026-10-25T18:00:00Z"),
                                  ("em uma semana", "2026-10-30T18:00:00Z"),
                                  ("até o dia vinte e seis de outubro de 2026", "2026-10-26T18:00:00Z")] {
            let value = MeetingOrganizerDatePolicy.resolve(metadata(date: spoken, context: context()))
            #expect(value.start == ISO8601DateFormatter().date(from: expected))
            #expect(!value.requiresDateReview)
        }
    }
    @Test func unknownStartDoesNotConfirmAValidEndAndWeekdaysStayReviewable() {
        let invalid = MeetingOrganizerDatePolicy.resolve(metadata(start: "no fim da tarde", end: "às 18h", context: context()))
        #expect(invalid.requiresDateReview && invalid.requiresEndReview && invalid.end == nil)
        for spoken in ["nesta sexta-feira", "sexta que vem", "próxima sexta"] {
            let value = MeetingOrganizerDatePolicy.resolve(metadata(date: spoken, context: context()))
            #expect(value.requiresDateReview && value.requiresEndReview)
        }
    }
    @Test func quarterHourExpressionsAndUncertainDates() {
        for (clock, expected) in [("às três e um quarto da tarde", "2026-10-24T18:15:00Z"),
                                  ("um quarto para as três da tarde", "2026-10-24T17:45:00Z")] {
            #expect(MeetingOrganizerDatePolicy.resolve(metadata(start: clock, context: context())).start == ISO8601DateFormatter().date(from: expected))
        }
        for text in ["daqui a alguns dias", "em dois dias úteis", "amanhã ou sexta"] {
            #expect(MeetingOrganizerDatePolicy.resolve(metadata(date: text, context: context())).start == nil)
        }
    }

}
