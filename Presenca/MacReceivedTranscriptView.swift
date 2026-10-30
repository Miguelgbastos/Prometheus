import SwiftUI

/// Reutiliza a leitura existente, limitada a janelas de cinco minutos.
/// Os nomes desta versão não criam modelos Speaker nem alteram os do iPhone.
struct MacReceivedTranscriptView: View {
    let version: CloudMacTranscription
    let onSeek: (TimeInterval) -> Void
    var showsAnalysis = true
    @State private var page = 0

    private var pageCount: Int { max(1, Int(ceil(version.sourceAudio.duration / 300))) }
    private var evidence: [TranscriptEvidence] {
        version.transcript.segments.filter { min(Int($0.startTime / 300), pageCount - 1) == min(page, pageCount - 1) }
            .map { TranscriptEvidence(id: $0.id, startTime: $0.startTime, endTime: $0.endTime,
                text: $0.text, speakerName: version.speakerName(for: $0.speakerID), speakerID: $0.speakerID) }
    }

    var body: some View {
        if version.speakers != nil {
            Label("Vozes da versão do Mac", systemImage: "person.2.wave.2")
                .font(.caption).foregroundStyle(.secondary)
            Text("As atribuições pertencem a esta versão. Os falantes da transcrição original do iPhone foram preservados.")
                .font(.caption).foregroundStyle(.secondary)
        }
        if showsAnalysis, let analysis = version.analysis {
            DisclosureGroup("Resumo e tarefas da versão do Mac") {
                Text(analysis.summary).textSelection(.enabled)
                ForEach(analysis.items) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(itemTitle(item.kind)).font(.caption).foregroundStyle(.secondary)
                        Text(item.text).textSelection(.enabled)
                        if let time = item.sourceTimestamp {
                            Button("Ouvir evidência") { onSeek(time) }.font(.caption)
                        }
                    }
                }
                Text("São sugestões; nenhum lembrete ou evento foi criado automaticamente.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        if pageCount > 1 {
            Picker("Trecho da transcrição do Mac", selection: $page) {
                ForEach(0..<pageCount, id: \.self) { index in
                    Text("Trecho \(index + 1) de \(pageCount)").tag(index)
                }
            }
        }
        FlowingTranscriptView(fallbackText: "Sem fala neste trecho.", evidence: evidence,
            participantNames: [], onSeek: onSeek)
    }

    private func itemTitle(_ kind: String) -> String {
        switch kind {
        case "decision": "Decisão"
        case "actionItem": "Tarefa"
        case "followUp": "Acompanhamento"
        case "topic": "Tópico"
        default: "Ponto principal"
        }
    }
}
