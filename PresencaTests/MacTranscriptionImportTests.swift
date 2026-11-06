import Foundation
import SwiftData
import Testing
@testable import Prometheus

struct MacTranscriptionImportTests {
    @Test @MainActor func separateVersionPersistsWithoutReplacingPhoneDataAndDoesNotDuplicate() throws {
        let container = try ModelContainer(for: Recording.self, AudioAsset.self, Transcript.self,
            TranscriptSegment.self, Speaker.self, MeetingAnalysis.self, AnalysisItem.self,
            ProcessingJob.self, ProcessingResult.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        let context = ModelContext(container)
        let recording = Recording(title: "Sintética", duration: 12, originalAudioPath: "/tmp/original.m4a")
        let original = Transcript(languageIdentifier: "pt-BR", engine: "iPhone", engineVersion: "1", text: "Texto original")
        original.recording = recording
        recording.transcripts.append(original)
        let speaker = Speaker(displayName: "Nome manual", localLabel: "Falante 1")
        speaker.recording = recording
        recording.speakers.append(speaker)
        let active = UUID()
        recording.activeResultID = active
        context.insert(recording)
        try context.save()
        let audio = CloudAudioDescriptor(format: "m4a", totalBytes: 100, duration: 12, checksum: "fixture",
            artifacts: [.init(remoteName: "audio.m4a", checksum: "fixture", byteCount: 100)])
        let version = fixture(recording: recording.id, source: original.id, audio: audio)
        let sync = CloudRecordingSyncCoordinator(transport: OfflinePhoneCloudTransport())
        #expect(try sync.acceptMacTranscription(version, recording: recording, audio: audio, in: context))
        #expect(try !sync.acceptMacTranscription(version, recording: recording, audio: audio, in: context))
        #expect(recording.transcripts.count == 1)
        #expect(original.text == "Texto original")
        #expect(recording.speakers.first?.displayName == "Nome manual")
        #expect(recording.activeResultID == active)
        #expect(recording.processingJobs.flatMap(\.results).count == 1)
        let reopened = ModelContext(container)
        let saved = try reopened.fetch(FetchDescriptor<ProcessingResult>())
        #expect(saved.count == 1)
        #expect(saved.first?.macTranscription == version)
        #expect(saved.first?.sourceTranscriptID == original.id)

        let analysis = CloudMeetingAnalysis(id: UUID(), summary: "Resumo desta versão", items: [
            .init(id: UUID(), kind: "actionItem", text: "Revisar plano", sourceTimestamp: 1, assignee: nil, dueDate: nil)
        ])
        let analyzed = CloudMacTranscription(schemaVersion: 2, recordingID: recording.id,
            sourceTranscriptID: original.id, sourceAudio: audio, createdAt: version.createdAt.addingTimeInterval(1),
            transcript: version.transcript, analysis: analysis)
        #expect(try sync.acceptMacTranscription(analyzed, recording: recording, audio: audio, in: context))
        #expect(try !sync.acceptMacTranscription(analyzed, recording: recording, audio: audio, in: context))
        #expect(try !sync.acceptMacTranscription(version, recording: recording, audio: audio, in: context))
        let updatedResults = recording.processingJobs.flatMap(\.results)
        #expect(updatedResults.count == 1)
        #expect(updatedResults.first?.macTranscription?.analysis == analysis)
        #expect(updatedResults.first?.summary == analysis.summary)
        #expect(recording.activeResultID == active)
        #expect(original.text == "Texto original")
        #expect(recording.speakers.first?.displayName == "Nome manual")

        let macSpeaker = CloudSpeaker(id: UUID(), displayName: "Ana", localLabel: "Voz 1", manuallyAdjusted: true)
        let word = version.transcript.segments[0]
        let withVoice = CloudTranscript(id: UUID(), languageIdentifier: version.transcript.languageIdentifier,
            engine: version.transcript.engine, engineVersion: version.transcript.engineVersion,
            text: version.transcript.text, segments: [
                .init(id: word.id, startTime: word.startTime, endTime: word.endTime,
                    text: word.text, speakerID: macSpeaker.id, confidence: word.confidence)
            ])
        let reviewed = CloudMacTranscription(schemaVersion: 3, recordingID: recording.id,
            sourceTranscriptID: original.id, sourceAudio: audio, createdAt: Date(timeIntervalSince1970: 2_000),
            transcript: withVoice, analysis: analysis, speakers: [macSpeaker])
        #expect(reviewed.hasOriginalContent(version.transcript))
        #expect(reviewed.speakerName(for: macSpeaker.id) == "Ana")
        #expect(try sync.acceptMacTranscription(reviewed, recording: recording, audio: audio, in: context))
        #expect(try !sync.acceptMacTranscription(reviewed, recording: recording, audio: audio, in: context))
        #expect(recording.processingJobs.flatMap(\.results).count == 2)
        #expect(recording.transcripts.map(\.id) == [original.id] && original.text == "Texto original")
        #expect(recording.speakers.count == 1 && recording.speakers[0].id == speaker.id)
        #expect(recording.speakers[0].displayName == "Nome manual" && recording.activeResultID == active)
        var malformed = reviewed
        malformed.speakers = [CloudSpeaker(id: macSpeaker.id, displayName: "Mudou sem nova identidade",
            localLabel: "Voz 1", manuallyAdjusted: true)]
        malformed.analysis = .init(id: UUID(), summary: "Outra análise", items: [])
        #expect(try !sync.acceptMacTranscription(malformed, recording: recording, audio: audio, in: context))
        malformed = reviewed
        malformed.speakers = [macSpeaker, macSpeaker]
        #expect(!malformed.isValid(for: recording.id, audio: audio, transcriptID: original.id))
        malformed.speakers = nil
        #expect(!malformed.isValid(for: recording.id, audio: audio, transcriptID: original.id))
        malformed = reviewed
        malformed.speakers = [CloudSpeaker(id: UUID(), displayName: "Voz desconhecida", localLabel: "Voz 2", manuallyAdjusted: false)]
        #expect(!malformed.isValid(for: recording.id, audio: audio, transcriptID: original.id))
        let renamedTranscript = CloudTranscript(id: UUID(), languageIdentifier: withVoice.languageIdentifier,
            engine: withVoice.engine, engineVersion: withVoice.engineVersion, text: withVoice.text, segments: withVoice.segments)
        let renamed = CloudMacTranscription(schemaVersion: 3, recordingID: recording.id,
            sourceTranscriptID: original.id, sourceAudio: audio, createdAt: Date(timeIntervalSince1970: 3_000), transcript: renamedTranscript,
            analysis: analysis, speakers: [.init(id: macSpeaker.id, displayName: "Ana revisada", localLabel: "Voz 1", manuallyAdjusted: true)])
        #expect(renamed.revisionID != reviewed.revisionID) // Mesmo resumo, outra identidade de publicação.
        #expect(try sync.acceptMacTranscription(renamed, recording: recording, audio: audio, in: context))
        #expect(recording.processingJobs.flatMap(\.results).count == 3)
        #expect(recording.processingJobs.flatMap(\.results).first { $0.id == reviewed.id }?.macTranscription == reviewed)
        let afterReview = ModelContext(container)
        let reviewResults = try afterReview.fetch(FetchDescriptor<ProcessingResult>())
        #expect(reviewResults.first { $0.id == renamed.id }?.macTranscription?.speakerName(for: macSpeaker.id) == "Ana revisada")
        #expect(recording.activeResultID == active && recording.speakers[0].displayName == "Nome manual")

        original.id = UUID()
        #expect(try !sync.acceptMacTranscription(version, recording: recording, audio: audio, in: context))
        #expect(!version.isValid(for: UUID(), audio: audio, transcriptID: version.sourceTranscriptID))
        let changedAudio = CloudAudioDescriptor(format: "m4a", totalBytes: 101, duration: 12, checksum: "other", artifacts: [])
        #expect(!version.isValid(for: recording.id, audio: changedAudio, transcriptID: version.sourceTranscriptID))
    }

    @Test func analysisRequiresEvidenceFromTheExactMacTranscript() throws {
        let id = UUID()
        let audio = CloudAudioDescriptor(format: "m4a", totalBytes: 100, duration: 12, checksum: "fixture", artifacts: [])
        let original = fixture(recording: id, source: nil, audio: audio)
        for time: TimeInterval? in [nil, 2, 99] {
            let invalid = CloudMacTranscription(schemaVersion: 2, recordingID: id, sourceTranscriptID: nil,
                sourceAudio: audio, createdAt: .now, transcript: original.transcript,
                analysis: .init(id: UUID(), summary: "Fixture", items: [
                    .init(id: UUID(), kind: "actionItem", text: "Não ancorada", sourceTimestamp: time, assignee: nil, dueDate: nil)
                ]))
            #expect(!invalid.isValid(for: id, audio: audio, transcriptID: nil))
        }
        let legacyData = try JSONEncoder.prometheusCloudEncoder.encode(original)
        let restored = try JSONDecoder.prometheusCloudDecoder.decode(CloudMacTranscription.self, from: legacyData)
        #expect(restored.analysis == nil)
        #expect(restored.isValid(for: id, audio: audio, transcriptID: nil))
    }

    @Test func versionsWithoutPhoneTranscriptAreBoundToNilAndRejectInvalidTimestampsOrVoices() {
        let id = UUID()
        let audio = CloudAudioDescriptor(format: "m4a", totalBytes: 100, duration: 12, checksum: "fixture", artifacts: [])
        let version = fixture(recording: id, source: nil, audio: audio)
        #expect(version.isValid(for: id, audio: audio, transcriptID: nil))
        #expect(!version.isValid(for: id, audio: audio, transcriptID: UUID()))
        for segment in [
            CloudTranscriptSegment(id: UUID(), startTime: .nan, endTime: 2, text: "inválido", speakerID: nil, confidence: nil),
            .init(id: UUID(), startTime: 1, endTime: 99, text: "inválido", speakerID: nil, confidence: nil),
            .init(id: UUID(), startTime: 1, endTime: 2, text: "voz inventada", speakerID: UUID(), confidence: nil)
        ] {
            let invalid = CloudMacTranscription(schemaVersion: 1, recordingID: id, sourceTranscriptID: nil,
                sourceAudio: audio, createdAt: .now,
                transcript: .init(id: UUID(), languageIdentifier: "pt-BR", engine: "fixture", engineVersion: "1",
                    text: segment.text, segments: [segment]))
            #expect(!invalid.isValid(for: id, audio: audio, transcriptID: nil))
        }
    }

    @Test @MainActor func receivedVersionWithoutPhoneTranscriptSurvivesDiskReopen() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("mac-received-test-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let configuration = ModelConfiguration(url: root.appendingPathComponent("library.store"), cloudKitDatabase: .none)
        let schema = Schema([Recording.self, AudioAsset.self, Transcript.self, TranscriptSegment.self,
            Speaker.self, MeetingAnalysis.self, AnalysisItem.self, ProcessingJob.self, ProcessingResult.self])
        let recordingID = UUID()
        let audio = CloudAudioDescriptor(format: "m4a", totalBytes: 100, duration: 12, checksum: "fixture", artifacts: [])
        let plain = fixture(recording: recordingID, source: nil, audio: audio)
        let voice = CloudSpeaker(id: UUID(), displayName: "Voz no disco", localLabel: "Voz 1", manuallyAdjusted: true)
        let version = CloudMacTranscription(schemaVersion: 3, recordingID: recordingID, sourceTranscriptID: nil,
            sourceAudio: audio, createdAt: plain.createdAt,
            transcript: .init(id: plain.id, languageIdentifier: plain.transcript.languageIdentifier,
                engine: plain.transcript.engine, engineVersion: plain.transcript.engineVersion,
                text: plain.transcript.text, segments: [
                    .init(id: plain.transcript.segments[0].id, startTime: 1, endTime: 3, text: plain.transcript.text,
                        speakerID: voice.id, confidence: nil)
                ]), speakers: [voice])
        do {
            let container = try ModelContainer(for: schema, configurations: configuration)
            let context = ModelContext(container)
            let recording = Recording(title: "Sem transcrição inicial", duration: 12, originalAudioPath: "/tmp/synthetic.m4a")
            recording.id = recordingID
            context.insert(recording)
            try context.save()
            #expect(try CloudRecordingSyncCoordinator(transport: OfflinePhoneCloudTransport()).acceptMacTranscription(version, recording: recording, audio: audio, in: context))
        }
        let reopened = try ModelContainer(for: schema, configurations: configuration)
        let context = ModelContext(reopened)
        let results = try context.fetch(FetchDescriptor<ProcessingResult>())
        #expect(results.count == 1)
        #expect(results[0].macTranscription == version)
        let recordings = try context.fetch(FetchDescriptor<Recording>())
        #expect(recordings[0].transcripts.isEmpty)
        #expect(recordings[0].activeResultID == nil)
    }

    private func fixture(recording: UUID, source: UUID?, audio: CloudAudioDescriptor) -> CloudMacTranscription {
        .init(schemaVersion: 1, recordingID: recording, sourceTranscriptID: source, sourceAudio: audio,
            createdAt: Date(timeIntervalSince1970: 1_000),
            transcript: .init(id: UUID(), languageIdentifier: "pt-BR", engine: "SpeechAnalyzer Mac", engineVersion: "1",
                text: "Versão do Mac", segments: [
                    .init(id: UUID(), startTime: 1, endTime: 3, text: "Versão do Mac", speakerID: nil, confidence: nil)
                ]))
    }
}
