import Foundation

/// Contratos e exportação reais do Mac, apenas dados sintéticos. Nenhum
/// seletor de arquivo, inferência, gravação ou acesso ao iCloud.
@main
struct MacAnalysisConsistencyChecks {
    @MainActor static func main() throws {
        let transcript = CloudTranscript(id: UUID(), languageIdentifier: "pt-BR", engine: "Fixture", engineVersion: "1",
            text: "Texto atual", segments: [.init(id: UUID(), startTime: 1, endTime: 5,
                text: "Texto atual", speakerID: nil, confidence: nil)])
        let item = CloudAnalysisItem(id: UUID(), kind: "actionItem", text: "Revisar proposta", sourceTimestamp: 1,
            assignee: nil, dueDate: nil)
        let analysis = CloudMeetingAnalysis(id: UUID(), summary: "Resumo verificável", items: [item])
        // Atribuir uma hipótese de voz não invalida o mesmo texto/tempo de
        // evidência já salva. A extração continua com a regra estrita de voz.
        let boundarySegments: [CloudTranscriptSegment] = [
            .init(id: UUID(), startTime: 1, endTime: 2, text: "Enviar", speakerID: UUID(), confidence: nil),
            .init(id: UUID(), startTime: 2, endTime: 3, text: "contrato", speakerID: UUID(), confidence: nil)
        ]
        let boundaryTranscript = CloudTranscript(id: UUID(), languageIdentifier: "pt-BR", engine: "Fixture", engineVersion: "1", text: "Enviar contrato", segments: boundarySegments)
        let boundaryItem = CloudAnalysisItem(id: UUID(), kind: "keyPoint", text: "Enviar contrato", sourceTimestamp: 1, assignee: nil, dueDate: nil,
            organizer: .make(intent: "none", kind: "keyPoint", quote: "Enviar contrato", dateText: nil, startTimeText: nil, endTimeText: nil, location: nil, context: nil))
        precondition(CloudMeetingAnalysis(id: UUID(), summary: "Assunto discutido", items: [boundaryItem]).isValid(for: boundaryTranscript, duration: 12))
        precondition(MeetingAnalysisPrompt.match(quote: "Enviar contrato", claimedTimestamp: 1, entries: boundarySegments.map {
            .init(timestamp: $0.startTime, text: $0.text, endTime: $0.endTime, speakerID: $0.speakerID)
        }) == nil)
        let envelope = CloudRecordingEnvelope(schemaVersion: 3, recordingID: UUID(), title: "Reunião sintética",
            createdAt: Date(timeIntervalSince1970: 100), startedAt: nil, endedAt: nil, duration: 12,
            state: "completed", notes: "Nota manual", languageIdentifier: "pt-BR", captureSessionID: nil,
            audio: .init(format: "m4a", totalBytes: 100, duration: 12, checksum: "fixture", artifacts: []),
            transcript: transcript, speakers: [], analysis: analysis, analysisSourceTranscriptID: transcript.id)
        precondition(envelope.analysisForCurrentTranscript == analysis)
        let data = try JSONEncoder.prometheusCloudEncoder.encode(envelope)
        let restored = try JSONDecoder.prometheusCloudDecoder.decode(CloudRecordingEnvelope.self, from: data)
        precondition(restored == envelope)
        precondition(export(envelope).contains(analysis.summary))
        precondition(export(envelope).contains(item.text))

        // Cache legado, ausência de proveniência e vínculo obsoleto: manter os
        // dados brutos para recuperação, sem apresentá-los como versão atual.
        for schema in [1, 2, 3] {
            var object = try JSONSerialization.jsonObject(with: data) as! [String: Any]
            object["schemaVersion"] = schema
            object.removeValue(forKey: "analysisSourceTranscriptID")
            let legacy = try JSONDecoder.prometheusCloudDecoder.decode(CloudRecordingEnvelope.self,
                from: JSONSerialization.data(withJSONObject: object))
            precondition(legacy.analysis == analysis && legacy.transcript == transcript)
            precondition(legacy.analysisForCurrentTranscript == nil)
            precondition(!export(legacy).contains(analysis.summary))
            precondition(!export(legacy).contains(item.text))
            precondition(export(legacy).contains(transcript.text) && export(legacy).contains("Nota manual"))
        }
        var stale = envelope
        stale.analysisSourceTranscriptID = UUID()
        precondition(stale.analysisForCurrentTranscript == nil && !export(stale).contains(analysis.summary))

        let good = CloudMacRefinement(schemaVersion: 1, id: UUID(), recordingID: envelope.recordingID,
            sourceTranscriptID: transcript.id, createdAt: Date(timeIntervalSince1970: 200), profileRaw: "quality",
            analysis: analysis, engineVersion: "Fixture")
        precondition(good.isValid(for: envelope.recordingID, transcript: transcript, duration: 12))
        precondition(export(stale, refinement: good).contains("Resultado refinado no Mac"))
        let bad = CloudMacRefinement(schemaVersion: 1, id: good.id, recordingID: UUID(), sourceTranscriptID: transcript.id,
            createdAt: good.createdAt, profileRaw: good.profileRaw, analysis: analysis, engineVersion: good.engineVersion)
        precondition(!bad.isValid(for: envelope.recordingID, transcript: transcript, duration: 12))
        precondition(!export(stale, refinement: bad).contains(analysis.summary))

        for kind in ["keyPoint", "topic", "decision", "actionItem", "followUp", "unknown"] {
            for timestamp: TimeInterval? in [nil, 1, 9, .nan, .infinity, -1, 999] {
                let candidate = CloudMeetingAnalysis(id: UUID(), summary: "Resumo", items: [
                    .init(id: UUID(), kind: kind, text: "Sugestão", sourceTimestamp: timestamp, assignee: nil, dueDate: nil)
                ])
                let expected = kind != "unknown" && (timestamp == 1 || (timestamp == nil && ["keyPoint", "topic"].contains(kind)))
                precondition(candidate.isValid(for: transcript, duration: 12) == expected)
            }
        }
        precondition(!CloudMeetingAnalysis(id: UUID(), summary: " ", items: []).isValid(for: transcript, duration: 12))
        for value in ["[]", "{}", " null ", "\"\"", "```\n[]\n```"] {
            let invalidSummary = CloudMeetingAnalysis(id: UUID(), summary: value, items: [item])
            precondition(!invalidSummary.isValid(for: transcript, duration: 12))
            precondition(invalidSummary.hasValidItems(for: transcript, duration: 12))
        }
        precondition(!CloudMeetingAnalysis(id: UUID(), summary: "Resumo", items: [item, item]).isValid(for: transcript, duration: 12))
        precondition(!analysis.isValid(for: transcript, duration: .nan))
        precondition(!analysis.isValid(for: transcript, duration: 0))
        print("PASS: envelope v3, legado preservado, resumo vinculado à transcrição, evidências e exportação sem versões obsoletas.")
    }

    @MainActor private static func export(_ envelope: CloudRecordingEnvelope, refinement: CloudMacRefinement? = nil) -> String {
        MacMeetingExport.content(envelope: envelope, refinement: refinement, format: .markdown, localVersion: nil)
    }
}
