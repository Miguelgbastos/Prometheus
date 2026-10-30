import Foundation
import FoundationModels
import Darwin

/// Inferência local opcional, apenas transcrições sintéticas. Nunca EventKit/CloudKit.
@main struct MacPromptQualityChecks {
    static func main() async {
        do { try await run() }
        catch { print("FAIL: \(error)"); fflush(stdout); exit(1) }
    }
    static func run() async throws {
        guard SystemLanguageModel.default.isAvailable else {
            print("NOT RUN: Foundation Models indisponível neste ambiente; qualidade semântica não validada.")
            return
        }
        let cases: [(String, [String])] = [
            ("negação", ["A reunião de amanhã foi cancelada. Não envie o contrato. Ainda não decidimos quem revisará a proposta."]),
            ("negação com destinatário", ["Ana, não envie o contrato amanhã.", "João, não agende a reunião de sexta.", "Pedro, não mande a proposta ao cliente."]),
            ("decisão e tarefa", ["Decidimos aprovar a proposta de cinco mil reais.", "Ana, envie o contrato amanhã. Ana respondeu: combinado, eu envio amanhã."]),
            ("compromisso", ["Combinamos uma reunião sexta às quinze horas para revisar o contrato. Ainda precisamos confirmar a sala."]),
            ("cancelamento posterior", ["Combinamos enviar o contrato amanhã.", "O envio do contrato foi cancelado. Não precisamos mais enviar o contrato."]),
            ("mudança posterior", ["Combinamos enviar o contrato amanhã.", "Mudou o prazo: o envio do contrato fica para sexta, em vez de amanhã."]),
            ("responsáveis distintos", ["Ana vai enviar o contrato amanhã.", "Bruno vai enviar o contrato amanhã. São dois envios independentes."])
        ]
        let caseFilter = ProcessInfo.processInfo.environment["PROMETHEUS_PROMPT_CASE"]
        let selectedCases = cases.filter { caseFilter == nil || $0.0 == caseFilter }
        guard !selectedCases.isEmpty else { throw Failure.unknownCase }
        for (name, lines) in selectedCases {
            print("START CASE \(name)"); fflush(stdout)
            // Exclusivo deste executável sintético: nunca fica indefinido,
            // nunca sinaliza processos Apple nem uma instância do app.
            let watchdog = Task.detached {
                do { try await Task.sleep(for: .seconds(180)) } catch { return }
                print("FAIL: timeout de 180s no caso sintético \(name); qualidade não validada.")
                fflush(stdout)
                exit(2)
            }
            defer { watchdog.cancel() }
            let transcript = CloudTranscript(id: UUID(), languageIdentifier: "pt-BR", engine: "Fixture", engineVersion: "1",
                text: lines.joined(separator: " "), segments: lines.enumerated().map { index, text in
                    .init(id: UUID(), startTime: Double(index * 10), endTime: Double(index * 10 + 9),
                        text: text, speakerID: nil, confidence: nil)
                })
            let result = try await MacRefinementEngine(inspectCandidates: { values in
                for value in values { print("CANDIDATE: \(value)") }
                fflush(stdout)
            }).refine(transcript: transcript, profile: .quality)
            print("CASE \(name): \(result.summary)")
            for item in result.items { print("  \(item.kind) @ \(item.sourceTimestamp ?? -1): \(item.text)") }
            fflush(stdout)
            guard result.isValid(for: transcript, duration: Double(lines.count * 10)) else { throw Failure.invalidOutput }
            let sources = result.items.compactMap { item -> AppleOrganizerSuggestionSource? in
                guard let kind = AnalysisItemKind(rawValue: item.kind) else { return nil }
                return .init(id: item.id, kind: kind, text: item.text, dueDate: item.dueDate,
                    organizer: item.organizer, sourceTimestamp: item.sourceTimestamp, assignee: item.assignee)
            }
            let calendar = AppleOrganizerSuggestionPolicy.calendarSuggestions(from: sources, defaultStartDate: .now)
            if ["negação", "negação com destinatário"].contains(name), result.items.contains(where: { ["actionItem", "followUp"].contains($0.kind) }) {
                throw Failure.inventedCommitment
            }
            if ["negação", "negação com destinatário"].contains(name), !calendar.isEmpty { throw Failure.inventedCommitment }
            if name == "decisão e tarefa", !result.items.contains(where: { $0.kind == "actionItem" }) { throw Failure.missingTask }
            if name == "compromisso", calendar.isEmpty { throw Failure.missingEvent }
            let commitments = result.items.filter { ["actionItem", "followUp"].contains($0.kind) }
            if name == "decisão e tarefa" {
                guard commitments.count == 1, commitments.first?.kind == "actionItem",
                      commitments.first?.assignee == "Ana", commitments.first?.organizer?.intent == .task,
                      commitments.first?.organizer?.dateText == "amanhã", calendar.isEmpty else { throw Failure.duplicateOrMisclassifiedTask }
            }
            if name == "compromisso" {
                guard commitments.count == 1, let item = commitments.first, let organizer = item.organizer,
                      organizer.intent == .event, item.assignee == nil, organizer.location == nil,
                      let startTime = organizer.startTimeText else { throw Failure.eventMetadataWrong }
                let withCaptureContext = MeetingOrganizerMetadata(intent: organizer.intent, quote: organizer.quote,
                    dateText: organizer.dateText, startTimeText: startTime, endTimeText: organizer.endTimeText,
                    location: organizer.location, context: .init(recordedAt: ISO8601DateFormatter().date(from: "2026-10-23T13:00:00Z")!, timeZoneIdentifier: "America/Sao_Paulo"))
                var calendar = Calendar(identifier: .gregorian)
                calendar.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
                guard let date = MeetingOrganizerDatePolicy.resolve(withCaptureContext).start,
                      calendar.component(.hour, from: date) == 15 else { throw Failure.eventMetadataWrong }
            }
            if name == "cancelamento posterior", !commitments.isEmpty { throw Failure.cancelledActionSurvived }
            if name == "mudança posterior", commitments.count != 1 || commitments.first?.organizer?.dateText != "sexta" { throw Failure.changeNotReconciled }
            if name == "responsáveis distintos", commitments.count != 2 || Set(commitments.compactMap(\.assignee)) != Set(["Ana", "Bruno"])
                || !commitments.allSatisfy({ $0.organizer?.intent == .task }) || !calendar.isEmpty { throw Failure.peopleMerged }
        }
        print("PASS: \(selectedCases.count) casos sintéticos com o modelo Apple local; não certifica reuniões reais, toda paráfrase ou toda expressão temporal.")
    }
    enum Failure: Error { case invalidOutput, inventedCommitment, missingTask, missingEvent, cancelledActionSurvived, changeNotReconciled, peopleMerged, unknownCase, duplicateOrMisclassifiedTask, eventMetadataWrong }
}
