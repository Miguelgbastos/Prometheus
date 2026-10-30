#if DEBUG
import AVFoundation
import CloudKit
import CryptoKit
import Foundation

/// Teste opt-in do transporte assinado. Só cria/lê/exclui um UUID sintético
/// desta execução, sem consultar áudio, texto ou metadados de reuniões reais.
enum MacCloudRoundTripValidation {
    static func runSummary() async {
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Prometheus/Validation", isDirectory: true)
        var report: [String: String] = ["status": "failed", "scope": "signed-mac-local-foundation-models-synthetic"]
        do {
            let texts = ["Nossa reunião definiu que vamos publicar a versão beta do Prometheus na sexta-feira.",
                "Miguel ficou responsável por revisar os testes de sincronização antes da publicação.",
                "Precisamos marcar outra reunião para discutir o resultado dos testes. A data ainda não foi definida."]
            let transcript = CloudTranscript(id: UUID(), languageIdentifier: "pt-BR", engine: "Synthetic text fixture", engineVersion: "1",
                text: texts.joined(separator: " "), segments: texts.enumerated().map { index, text in
                    .init(id: UUID(), startTime: Double(index) * 20, endTime: Double(index + 1) * 20, text: text, speakerID: nil, confidence: 1)
                })
            let analysis = try await MacRefinementEngine().refine(transcript: transcript, profile: .efficient)
            guard analysis.isValid(for: transcript, duration: 60),
                  analysis.items.contains(where: { $0.kind == "actionItem" || $0.kind == "decision" }) else {
                throw MacTranscriptionError.invalidCheckpoint
            }
            report["status"] = "passed"
            report["summaryPresent"] = String(!analysis.summary.isEmpty)
            report["evidenceValidated"] = "true"
            report["itemCount"] = String(analysis.items.count)
        } catch { report["error"] = error.localizedDescription }
        report["finishedAt"] = ISO8601DateFormatter().string(from: .now)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try? JSONSerialization.data(withJSONObject: report, options: [.sortedKeys, .prettyPrinted])
            .write(to: root.appendingPathComponent("summary-result.json"), options: .atomic)
    }
    static func run() async {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let root = support.appendingPathComponent("Prometheus/Validation/Cloud-\(UUID())", isDirectory: true)
        var report: [String: String] = ["status": "failed", "scope": "signed-mac-cloudkit-development-synthetic"]
        let cloud = CKContainer(identifier: CloudRecordingImporter.containerIdentifier)
        let importer = CloudRecordingImporter(container: cloud)
        let deletion = CloudRecordingDeletionTransport(database: cloud.privateCloudDatabase)
        var fixtureID: UUID?
        var published = false
        do {
            let local = MacLocalRecordingStore(root: root.appendingPathComponent("capture"))
            let draft = MacCaptureDraft(id: UUID(), createdAt: .now, title: "Validação sintética Prometheus", languageIdentifier: "pt-BR")
            fixtureID = draft.id
            let url = try await local.begin(draft)
            let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 22_050)!
            buffer.frameLength = 22_050
            for index in 0..<22_050 { buffer.floatChannelData![0][index] = Float(sin(Double(index) / 15) * 0.1) }
            do {
                let file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC,
                    AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 96_000])
                try file.write(from: buffer)
            }
            let capture = try await local.finish(draft)
            let envelope = capture.envelope
            published = true // inclui upload parcial, para limpeza em caso de falha
            try await importer.uploadCapture(envelope, directory: capture.directory)
            let download = try await importer.importOriginalAudio(for: envelope)
            let before = try Data(contentsOf: url)
            let after = try Data(contentsOf: download.appendingPathComponent("audio.m4a"))
            guard SHA256.hash(data: before) == SHA256.hash(data: after) else { throw MacAudioImportError.integrityMismatch }
            report["originalRoundTrip"] = "passed"

            let metadata = CloudMeetingMetadataStore(database: cloud.privateCloudDatabase)
            let baseline = MeetingMetadataValues(title: envelope.title, notes: envelope.notes)
            guard let a = try await metadata.exchange(recordingID: envelope.id, local: baseline, state: nil, initialBaseline: baseline),
                  let b = try await metadata.exchange(recordingID: envelope.id, local: baseline, state: nil, initialBaseline: baseline) else {
                throw CloudMacWorkError.stale
            }
            var titleEdit = a.local; titleEdit.title = "Título sintético revisado"
            guard let changedTitle = try await metadata.exchange(recordingID: envelope.id, local: titleEdit, state: a.state, initialBaseline: baseline) else { throw CloudMacWorkError.stale }
            var noteEdit = b.local; noteEdit.notes = "Notas sintéticas independentes"
            guard let merged = try await metadata.exchange(recordingID: envelope.id, local: noteEdit, state: b.state, initialBaseline: baseline),
                  merged.local.title == titleEdit.title, merged.local.notes == noteEdit.notes else { throw CloudMacWorkError.stale }
            var competing = changedTitle.local; competing.title = "Outra edição sintética"
            var competingRemote = merged.local; competingRemote.title = "Título remoto sintético"
            _ = try await metadata.exchange(recordingID: envelope.id, local: competingRemote, state: merged.state, initialBaseline: baseline)
            guard let conflict = try await metadata.exchange(recordingID: envelope.id, local: competing, state: changedTitle.state, initialBaseline: baseline),
                  conflict.state.conflicts["title"] != nil, conflict.local.title == competing.title else { throw CloudMacWorkError.stale }
            report["metadataMergeAndConflict"] = "passed"

            let work = CloudAutomaticProcessingStore(database: cloud.privateCloudDatabase, enrichment: true)
            guard let lease = try await work.acquire(envelope, owner: UUID()),
                  try await work.acquire(envelope, owner: UUID()) == nil else { throw CloudMacWorkError.busy }
            let transcript = CloudTranscript(id: UUID(), languageIdentifier: "pt-BR", engine: "Synthetic validation only", engineVersion: "1",
                text: "Texto sintético, sem inferência.", segments: [.init(id: UUID(), startTime: 0, endTime: envelope.duration,
                    text: "Texto sintético, sem inferência.", speakerID: nil, confidence: 1)])
            let version = CloudMacTranscription(schemaVersion: 3, recordingID: envelope.id, sourceTranscriptID: nil,
                sourceAudio: envelope.audio, createdAt: .now, transcript: transcript,
                analysis: .init(id: UUID(), summary: "Resumo sintético, não gerado por IA.", items: []), speakers: [])
            let renewed = try await work.renew(lease, envelope: envelope)
            try await work.complete(renewed, envelope: envelope, result: version)
            let reopened = CloudAutomaticProcessingStore(database: cloud.privateCloudDatabase, enrichment: true)
            guard try await reopened.completedResult(for: envelope)?.revisionID == version.revisionID,
                  try await reopened.acquire(envelope, owner: UUID()) == nil else { throw CloudMacWorkError.stale }
            report["exclusiveLeaseAndResultReturn"] = "passed"
            try await deletion.delete(.init(recordingID: envelope.id, deletedAt: .now, artifactNames: ["audio.m4a"], localAudioPath: nil))
            guard try await deletion.isDeleted(envelope.id) else { throw CloudMacWorkError.stale }
            do {
                _ = try await cloud.privateCloudDatabase.record(for: .init(recordName: "enrichment-\(envelope.id.uuidString.lowercased())"))
                throw CloudMacWorkError.stale
            } catch let error as CKError where error.code == .unknownItem { }
            report["terminalDeletionAndCleanup"] = "passed"
            published = false
            report["status"] = "passed"
        } catch {
            report["error"] = String(describing: type(of: error)) + ": " + error.localizedDescription
        }
        if published, let fixtureID {
            do {
                try await deletion.delete(.init(recordingID: fixtureID, deletedAt: .now, artifactNames: ["audio.m4a"], localAudioPath: nil))
                report["failureCleanup"] = "passed"
            } catch { report["cleanupRequiredFixtureID"] = fixtureID.uuidString }
        }
        report["finishedAt"] = ISO8601DateFormatter().string(from: .now)
        let output = support.appendingPathComponent("Prometheus/Validation/cloud-roundtrip-result.json")
        try? FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONSerialization.data(withJSONObject: report, options: [.sortedKeys, .prettyPrinted]).write(to: output, options: .atomic)
        // Conserva apenas o relatório; a fixture não é uma gravação do usuário.
        try? FileManager.default.removeItem(at: root)
    }
}
#endif
