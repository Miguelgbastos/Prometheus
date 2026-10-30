import Foundation
import FoundationModels
import Darwin

/// Diagnóstico opt-in apenas com frases sintéticas. Guarda evidência sobre
/// quais schemas o modelo aceita; não altera guardrails nem dados do sistema.
@main struct MacMetadataShapeChecks {
    static func main() async {
        let watchdog = Task.detached {
            do { try await Task.sleep(for: .seconds(180)) } catch { return }
            print("TIMEOUT metadata schema diagnostic"); fflush(stdout); exit(2)
        }
        defer { watchdog.cancel() }
        let quote = "Combinamos uma reunião sexta às quinze horas para revisar o contrato. Ainda precisamos confirmar a sala."
        let instructions = "Transforme somente o texto fornecido em dados estruturados. Copie trechos literalmente. Campos ausentes ficam vazios."
        let session = LanguageModelSession(model: SystemLanguageModel.default, instructions: instructions)
        do {
            print("START nullableDate"); fflush(stdout)
            let output = try await session.respond(to: "Data literal do encontro neste texto: \(quote)", generating: ShapeNullableDate.self,
                options: .init(samplingMode: .greedy, maximumResponseTokens: 100)).content
            print("nullableDate: \(output.dateText ?? "nil")")
        } catch { print("nullableDate FAILED: \(error)") }
        fflush(stdout)
        do {
            print("START plainDate"); fflush(stdout)
            let output = try await LanguageModelSession(model: SystemLanguageModel.default, instructions: instructions)
                .respond(to: "Copie somente o dia, sem horário, por exemplo sexta: \(quote)", generating: ShapePlainDate.self,
                    options: .init(samplingMode: .greedy, maximumResponseTokens: 100)).content
            print("plainDate: \(output.value)")
        } catch { print("plainDate FAILED: \(error)") }
        fflush(stdout)
        do {
            print("START literalIndices"); fflush(stdout)
            let output = try await LanguageModelSession(model: SystemLanguageModel.default, instructions: instructions)
                .respond(to: "Escolha os índices dos trechos que descrevem o prazo atual e o responsável. -1 se ausente. Texto: Ana vai enviar contrato amanhã. Mudou o prazo: Ana enviará o contrato sexta, em vez de amanhã. Datas: 0=amanhã;1=sexta. Pessoas: 0=Ana;1=Bruno.", generating: ShapeLiteralIndices.self,
                    options: .init(samplingMode: .greedy, maximumResponseTokens: 100)).content
            print("literalIndices: date=\(output.dateIndex) person=\(output.personIndex)")
        } catch { print("literalIndices FAILED: \(error)") }
        fflush(stdout)
        do {
            print("START nullablePerson"); fflush(stdout)
            let output = try await LanguageModelSession(model: SystemLanguageModel.default, instructions: instructions)
                .respond(to: "Copie o nome literal da pessoa que vai enviar o contrato: Ana vai enviar o contrato amanhã.", generating: ShapeNullablePerson.self,
                    options: .init(samplingMode: .greedy, maximumResponseTokens: 100)).content
            print("nullablePerson: \(output.assignee ?? "nil")")
        } catch { print("nullablePerson FAILED: \(error)") }
        fflush(stdout)
    }
}
@Generable private struct ShapeNullableDate: Sendable {
    @Guide(description: "Dia literal, por exemplo sexta, ou null se ausente.") var dateText: String?
}
@Generable private struct ShapePlainDate: Sendable {
    @Guide(description: "Dia literal, por exemplo sexta; vazio se ausente.") var value: String
}
@Generable private struct ShapeLiteralIndices: Sendable {
    @Guide(description: "Índice da data atual na lista fornecida, -1 se ausente.") var dateIndex: Int
    @Guide(description: "Índice da pessoa responsável na lista fornecida, -1 se ausente.") var personIndex: Int
}
@Generable private struct ShapeNullablePerson: Sendable {
    @Guide(description: "Nome copiado literalmente, ou null se ausente.") var assignee: String?
}
