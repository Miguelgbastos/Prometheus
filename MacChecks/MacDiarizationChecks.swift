import AVFoundation
import CryptoKit
import Foundation
actor AutomaticStepProbe {
    private var steps: [MacAutomaticStep] = []
    func record(_ step: MacAutomaticStep) { steps.append(step) }
    func recorded() -> [MacAutomaticStep] { steps }
}

actor PlannedAutomaticSummary: MacMeetingAnalyzing {
    let fail: Bool
    let invalid: Bool
    private var count = 0
    init(fail: Bool = false, invalid: Bool = false) { self.fail = fail; self.invalid = invalid }
    func calls() -> Int { count }
    func refine(transcript: CloudTranscript, profile: MacRefinementProfile) throws -> CloudMeetingAnalysis {
        count += 1
        if fail { throw MacRefinementError.emptyTranscript }
        return .init(id: UUID(), summary: invalid ? "" : "Resumo sintético validado", items: [])
    }
}

actor PlannedSummaryRepair: MacMeetingAnalyzing {
    private var repaired = 0
    func repairs() -> Int { repaired }
    func refine(transcript: CloudTranscript, profile: MacRefinementProfile) throws -> CloudMeetingAnalysis {
        preconditionFailure("Reextração desnecessária de itens válidos")
    }
    func repairSummary(_ analysis: CloudMeetingAnalysis, transcript: CloudTranscript, profile: MacRefinementProfile) -> CloudMeetingAnalysis {
        repaired += 1
        return .init(id: UUID(), summary: "Resumo reparado", items: analysis.items)
    }
}

actor PlannedMacSpeakers: MacSpeakerIdentifying {
    let failSecond: Bool
    let cancelSecond: Bool
    private var processed = 0
    init(failSecond: Bool = false, cancelSecond: Bool = false) {
        self.failSecond = failSecond
        self.cancelSecond = cancelSecond
    }
    func calls() -> Int { processed }
    func identify(audio: AudioAssetDescriptor, checkpoint: DiarizationCheckpoint?,
        progress: @escaping @Sendable (Double, String) async -> Void,
        save: @escaping @Sendable (DiarizationCheckpoint) async throws -> Void) async throws {
        var state = checkpoint ?? DiarizationCheckpoint(audioDuration: audio.duration, expectedSpeakerCount: nil)
        if state.speakerProfiles.isEmpty {
            for index in 0..<4 { state.speakerProfiles[UUID().uuidString] = [Float(index + 1), 0] }
            state.nextSpeakerIndex = 4
        }
        let speakers = state.speakerProfiles.keys.sorted().compactMap(UUID.init(uuidString:))
        for window in DiarizationWindowingPolicy.chunks(for: audio.duration)
            where !state.windows.contains(where: { $0.index == window.index }) {
            processed += 1
            if failSecond && processed == 2 { throw URLError(.cannotDecodeContentData) }
            if cancelSecond && processed == 2 { throw CancellationError() }
            let width = (window.end - window.contentStart) / 4
            state.windows.append(.init(index: window.index, segments: speakers.enumerated().map { index, speaker in
                .init(speakerID: speaker, startTime: window.contentStart + Double(index) * width,
                    endTime: window.contentStart + Double(index + 1) * width, confidence: 1)
            }))
            try await save(state)
        }
    }
}

@main struct MacDiarizationChecks {
    @MainActor static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("prometheus-diarization-checks-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("synthetic.caf")
        let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
        do {
            let output = try AVAudioFile(forWriting: url, settings: format.settings)
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_000)!
            buffer.frameLength = 16_000
            for index in 0..<16_000 { buffer.floatChannelData![0][index] = 0 }
            for _ in 0..<4 { try output.write(from: buffer) }
        }
        let originalHash = SHA256.hash(data: try Data(contentsOf: url))
        let materializer = SegmentedAudioChunkMaterializer()
        let sample = try await materializer.materialize(audio: .init(url: url, duration: 4, format: "caf"),
            chunk: .init(index: 0, audioStart: 1, contentStart: 1, end: 3))
        let sampleFile = try AVAudioFile(forReading: sample.url)
        precondition(sampleFile.length == 32_000)
        await materializer.remove(sample)
        precondition(!FileManager.default.fileExists(atPath: sample.url.path))

        let audio = CloudAudioDescriptor(format: "caf", totalBytes: 0, duration: 1_300, checksum: "fixture", artifacts: [])
        let envelope = CloudRecordingEnvelope(schemaVersion: 2, recordingID: UUID(), title: "Fixture", createdAt: .now,
            startedAt: nil, endedAt: nil, duration: 1_300, state: "completed", notes: "",
            languageIdentifier: "pt-BR", captureSessionID: nil, audio: audio, transcript: nil, speakers: nil, analysis: nil)
        let analysis = CloudMeetingAnalysis(id: UUID(), summary: "Preservar", items: [])
        let checkpoint = MacTranscriptionCheckpoint(schemaVersion: 1, recordingID: envelope.id, transcriptID: UUID(),
            sourceAudio: audio, sourceTranscriptID: nil, localeIdentifier: "pt-BR", engineVersion: "fixture", duration: 1_300,
            chunks: (0..<22).map { index in
                [.init(id: UUID(), startTime: Double(index) * 60 + 1, endTime: Double(index) * 60 + 2,
                    text: "Texto", speakerID: nil, confidence: nil)]
            }, isComplete: true, analysis: analysis)
        let store = MacTranscriptionStore(root: root.appendingPathComponent("state"))
        try await store.save(checkpoint)
        do {
            _ = try await MacDiarizationEngine(store: store, provider: PlannedMacSpeakers(failSecond: true))
                .identify(envelope: envelope, url: url, progress: { _, _ in })
            preconditionFailure("Falha da segunda janela foi ignorada")
        } catch let error as URLError { precondition(error.code == .cannotDecodeContentData) }
        let partial = try await store.load(for: envelope)!
        precondition(MacDiarizationPresentation.state(in: partial)?.windows.count == 1)
        precondition(partial.analysis == analysis && partial.transcript == checkpoint.transcript)
        let partialSpeakers = MacDiarizationPresentation.speakerIDs(in: partial)
        precondition(partialSpeakers.count == 4)
        let speakerID = partialSpeakers[0]

        let resumed = PlannedMacSpeakers()
        let complete = try await MacDiarizationEngine(store: store, provider: resumed)
            .identify(envelope: envelope, url: url, progress: { _, _ in })
        let resumedCalls = await resumed.calls()
        precondition(resumedCalls == 2 && complete.diarizationComplete == true)
        precondition(MacDiarizationPresentation.speakerIDs(in: complete) == partialSpeakers)
        precondition(complete.analysis == analysis && complete.transcript == checkpoint.transcript)
        let reused = PlannedMacSpeakers()
        _ = try await MacDiarizationEngine(store: store, provider: reused)
            .identify(envelope: envelope, url: url, progress: { _, _ in })
        let reusedCalls = await reused.calls()
        precondition(reusedCalls == 0)
        let cancellationStore = MacTranscriptionStore(root: root.appendingPathComponent("canceled"))
        try await cancellationStore.save(checkpoint)
        do {
            _ = try await MacDiarizationEngine(store: cancellationStore, provider: PlannedMacSpeakers(cancelSecond: true))
                .identify(envelope: envelope, url: url, progress: { _, _ in })
            preconditionFailure("Cancelamento ignorado")
        } catch is CancellationError {}
        let canceled = try await cancellationStore.load(for: envelope)!
        precondition(canceled.diarizationComplete == false)
        precondition(MacDiarizationPresentation.state(in: canceled)?.windows.count == 1)
        precondition(canceled.transcript == checkpoint.transcript)
        let transcription = MacTranscriptionCoordinator(store: store)
        await transcription.load(envelope)
        await MacDiarizationCoordinator().rename(speakerID, name: "  Maria  ", envelope: envelope, transcription: transcription)
        let renamed = try await MacTranscriptionStore(root: root.appendingPathComponent("state")).load(for: envelope)!
        precondition(renamed.speakerNames?[speakerID] == "Maria" && renamed.analysis == analysis)

        let coordinator = MacDiarizationCoordinator()
        await coordinator.refreshPresentation(envelope, transcription: transcription)
        let beforeMerge = coordinator.displayTranscripts[envelope.id]!
        let destination = partialSpeakers[1]
        await coordinator.review(renamed, envelope: envelope, transcription: transcription,
            source: speakerID, target: destination)
        let merged = try await store.load(for: envelope)!
        precondition(coordinator.errors[envelope.id] == nil)
        precondition(MacDiarizationPresentation.speakerIDs(in: merged).count == 3)
        precondition(!MacDiarizationPresentation.speakerIDs(in: merged).contains(speakerID))
        precondition(merged.diarizationData == complete.diarizationData && merged.analysis == analysis)
        precondition(merged.transcript == checkpoint.transcript && merged.speakerNames?[speakerID] == "Maria")
        precondition(merged.speakerReviewUndo?.count == 1)
        let mergedDisplay = coordinator.displayTranscripts[envelope.id]!
        precondition(mergedDisplay.segments.map(\.id) == beforeMerge.segments.map(\.id))
        precondition(mergedDisplay.segments.map(\.text) == beforeMerge.segments.map(\.text))
        for (before, after) in zip(beforeMerge.segments, mergedDisplay.segments) where before.speakerID == speakerID {
            precondition(after.speakerID == destination && after.startTime == before.startTime && after.endTime == before.endTime)
        }
        // Uma confirmação antiga não pode substituir correções mais recentes.
        await coordinator.review(renamed, envelope: envelope, transcription: transcription,
            source: partialSpeakers[2], target: destination)
        precondition(coordinator.errors[envelope.id] != nil)
        let unchanged = try await store.load(for: envelope)!
        precondition(unchanged == merged)

        await coordinator.review(merged, envelope: envelope, transcription: transcription,
            source: destination, target: partialSpeakers[2])
        let chained = try await store.load(for: envelope)!
        let review = try MacSpeakerReview.load(from: chained)
        precondition(review.redirects[speakerID] == partialSpeakers[2] && review.redirects[destination] == partialSpeakers[2])
        precondition(MacDiarizationPresentation.speakerIDs(in: chained).count == 2)
        precondition(MacDiarizationPresentation.name(for: partialSpeakers[2], in: chained) == "Voz 3")
        await coordinator.review(chained, envelope: envelope, transcription: transcription, undo: true)
        let undoneOnce = try await store.load(for: envelope)!
        precondition(undoneOnce.speakerReviewData == merged.speakerReviewData)
        await coordinator.review(undoneOnce, envelope: envelope, transcription: transcription, undo: true)
        let undone = try await MacTranscriptionStore(root: root.appendingPathComponent("state")).load(for: envelope)!
        precondition(MacDiarizationPresentation.speakerIDs(in: undone) == partialSpeakers)
        precondition(coordinator.displayTranscripts[envelope.id] == beforeMerge)
        precondition(undone.speakerReviewUndo?.isEmpty == true && undone.analysis == analysis)
        precondition(undone.speakerNames?[speakerID] == "Maria" && undone.diarizationData == complete.diarizationData)

        // Reidentificação limpa a revisão antiga sem modificar o áudio ou o texto.
        try await store.restartSpeakerIdentification(for: envelope)
        let restarted = try await MacTranscriptionStore(root: root.appendingPathComponent("state")).load(for: envelope)!
        precondition(restarted.diarizationData == nil && restarted.diarizationComplete == false)
        precondition(restarted.speakerNames == nil && restarted.speakerReviewData == nil)
        precondition(restarted.transcript == undone.transcript && restarted.analysis == undone.analysis)
        let reprocessedHash = SHA256.hash(data: try Data(contentsOf: url))
        precondition(reprocessedHash == originalHash)
        let automatic = DiarizationSpeakerConstraintPolicy.configuration(expectedSpeakerCount: nil)
        precondition(automatic.clustering.constrainedAssignment)
        precondition(automatic.clustering.numSpeakers == nil && automatic.clustering.minSpeakers == nil
            && automatic.clustering.maxSpeakers == nil)

        func rejects(_ action: () throws -> Void) {
            do { try action(); preconditionFailure("Revisão inválida foi aceita") } catch {}
        }
        var invalid = review
        invalid.redirects = [speakerID: destination, destination: speakerID]
        rejects { try invalid.validate(chained) }
        invalid.redirects = [UUID(): destination]
        rejects { try invalid.validate(chained) }
        var stale = chained
        stale.diarizationData = Data("outro processamento".utf8)
        rejects { try review.validate(stale) }
        var invalidMerge = try MacSpeakerReview(checkpoint: complete)
        rejects { try invalidMerge.merge(speakerID, into: speakerID, checkpoint: complete) }
        rejects { try invalidMerge.merge(speakerID, into: UUID(), checkpoint: complete) }
        var corrupt = complete
        corrupt.speakerReviewData = Data("inválido".utf8)
        rejects { _ = try MacSpeakerReview.load(from: corrupt) }

        var legacy = try MacSpeakerReview(checkpoint: complete)
        legacy.schemaVersion = 1
        var legacyCheckpoint = complete
        legacyCheckpoint.speakerReviewData = try JSONEncoder.prometheusCloudEncoder.encode(legacy)
        let migrated = try MacSpeakerReview.load(from: legacyCheckpoint)
        precondition(migrated.schemaVersion == 2)
        legacy.schemaVersion = 3
        legacyCheckpoint.speakerReviewData = try JSONEncoder.prometheusCloudEncoder.encode(legacy)
        rejects { _ = try MacSpeakerReview.load(from: legacyCheckpoint) }

        // Um parágrafo visual contém vários fragmentos originais: a correção deve alcançar todos.
        var reading = complete
        let words: [CloudTranscriptSegment] = (0..<3).map { index in
            .init(id: UUID(), startTime: Double(index) / 2, endTime: Double(index + 1) / 2,
                text: "Palavra \(index)", speakerID: nil, confidence: nil)
        }
        let later = CloudTranscriptSegment(id: UUID(), startTime: 301, endTime: 302,
            text: "Outro trecho", speakerID: nil, confidence: nil)
        reading.chunks = (0..<22).map { $0 == 0 ? words : ($0 == 5 ? [later] : []) }
        let automaticReading = MacDiarizationPresentation.transcript(in: reading)
        let paragraphs = MacTranscriptPresentation.reviewableParagraphs(in: automaticReading, page: 0)
        precondition(paragraphs.count == 1 && paragraphs[0].sourceSegmentIDs == words.map(\.id))
        precondition(MacTranscriptPresentation.paragraphs(in: automaticReading, page: 0) == paragraphs.map(\.segment))
        precondition(MacTranscriptPresentation.reviewableParagraphs(in: automaticReading, page: 1).first?.sourceSegmentIDs == [later.id])
        let longSegments: [CloudTranscriptSegment] = (0..<7_200).map { index in
            .init(id: UUID(), startTime: Double(index * 2), endTime: Double(index * 2 + 1),
                text: "Palavra", speakerID: partialSpeakers[(index / 100) % 4], confidence: nil)
        }
        let longTranscript = CloudTranscript(id: UUID(), languageIdentifier: "pt-BR", engine: "fixture",
            engineVersion: "fixture", text: "Fixture de quatro horas", segments: longSegments)
        precondition(MacTranscriptPresentation.pageCount(for: longTranscript) == 48)
        let represented = (0..<48).flatMap {
            MacTranscriptPresentation.reviewableParagraphs(in: longTranscript, page: $0).flatMap(\.sourceSegmentIDs)
        }
        precondition(represented == longSegments.map(\.id) && Set(represented).count == 7_200)
        let reviewStore = MacTranscriptionStore(root: root.appendingPathComponent("review"))
        try await reviewStore.save(reading)
        let reader = MacTranscriptionCoordinator(store: reviewStore)
        let editor = MacDiarizationCoordinator()
        await reader.load(envelope)
        let ids = paragraphs[0].sourceSegmentIDs
        await editor.edit(.separate(ids), expected: reading, envelope: envelope, transcription: reader)
        let split = try await reviewStore.load(for: envelope)!
        let newSpeaker = try MacSpeakerReview.load(from: split).createdSpeakerIDs!.first!
        precondition(editor.errors[envelope.id] == nil && MacDiarizationPresentation.speakerIDs(in: split).count == 5)
        precondition(editor.displayTranscript(for: split) != nil && editor.displayTranscript(for: reading) == nil)
        precondition(MacDiarizationPresentation.name(for: newSpeaker, in: split) == "Voz 5")
        let splitDisplay = editor.displayTranscripts[envelope.id]!
        precondition(splitDisplay.segments.prefix(3).allSatisfy { $0.speakerID == newSpeaker })
        precondition(splitDisplay.segments.last == automaticReading.segments.last)
        precondition(split.transcript == reading.transcript && split.diarizationData == complete.diarizationData)
        precondition(split.analysis == analysis)
        await editor.rename(newSpeaker, name: "Ana", envelope: envelope, transcription: reader)
        let namedSplit = try await reviewStore.load(for: envelope)!
        precondition(namedSplit.speakerNames?[newSpeaker] == "Ana")

        await editor.edit(.assign(ids, nil), expected: namedSplit, envelope: envelope, transcription: reader)
        let unassigned = try await reviewStore.load(for: envelope)!
        precondition(editor.displayTranscripts[envelope.id]!.segments.prefix(3).allSatisfy { $0.speakerID == nil })
        precondition(!MacDiarizationPresentation.speakerIDs(in: unassigned).contains(newSpeaker))
        await editor.edit(.assign(ids, destination), expected: namedSplit, envelope: envelope, transcription: reader)
        precondition(editor.errors[envelope.id] != nil)
        let stillUnassigned = try await reviewStore.load(for: envelope)!
        precondition(stillUnassigned == unassigned)
        await editor.edit(.undo, expected: unassigned, envelope: envelope, transcription: reader)
        let restoredSplit = try await reviewStore.load(for: envelope)!
        precondition(restoredSplit.speakerReviewData == namedSplit.speakerReviewData)
        precondition(editor.displayTranscripts[envelope.id]!.segments.prefix(3).allSatisfy { $0.speakerID == newSpeaker })
        await editor.edit(.merge(newSpeaker, destination), expected: restoredSplit, envelope: envelope, transcription: reader)
        let mergedManual = try await reviewStore.load(for: envelope)!
        precondition(editor.displayTranscripts[envelope.id]!.segments.prefix(3).allSatisfy { $0.speakerID == destination })
        precondition(!MacDiarizationPresentation.speakerIDs(in: mergedManual).contains(newSpeaker))
        await editor.edit(.undo, expected: mergedManual, envelope: envelope, transcription: reader)
        let restoredAgain = try await reviewStore.load(for: envelope)!
        await editor.edit(.automatic(ids), expected: restoredAgain, envelope: envelope, transcription: reader)
        let reset = try await reviewStore.load(for: envelope)!
        precondition(editor.displayTranscripts[envelope.id] == automaticReading)
        precondition(!MacDiarizationPresentation.speakerIDs(in: reset).contains(newSpeaker))
        await editor.edit(.undo, expected: reset, envelope: envelope, transcription: reader)
        let finalReview = try await MacTranscriptionStore(root: root.appendingPathComponent("review")).load(for: envelope)!
        precondition(finalReview.speakerNames?[newSpeaker] == "Ana" && finalReview.transcript == reading.transcript)
        precondition(MacDiarizationPresentation.transcript(in: finalReview) == splitDisplay)
        await editor.edit(.assign([UUID()], destination), expected: finalReview, envelope: envelope, transcription: reader)
        precondition(editor.errors[envelope.id] != nil)
        let afterRejected = try await reviewStore.load(for: envelope)!
        precondition(afterRejected == finalReview)
        var badAssignment = try MacSpeakerReview.load(from: finalReview)
        badAssignment.assignments = [.init(segmentID: ids[0], speakerID: newSpeaker), .init(segmentID: ids[0], speakerID: nil)]
        rejects { try badAssignment.validate(finalReview) }
        var selectionReview = try MacSpeakerReview(checkpoint: reading)
        rejects { try selectionReview.apply(.assign([ids[0], ids[0]], destination), checkpoint: reading) }
        rejects { try selectionReview.apply(.assign([], destination), checkpoint: reading) }
        rejects { try selectionReview.apply(.assign(ids, UUID()), checkpoint: reading) }

        for index in 0..<25 {
            let latest = try await reviewStore.load(for: envelope)!
            await editor.edit(.assign(ids, index.isMultiple(of: 2) ? destination : nil), expected: latest,
                envelope: envelope, transcription: reader)
        }
        let boundedHistory = try await reviewStore.load(for: envelope)!
        precondition(boundedHistory.speakerReviewUndo?.count == 20)
        precondition(boundedHistory.transcript == reading.transcript && boundedHistory.analysis == reading.analysis)

        let other = UUID()
        var crossing = checkpoint
        crossing.chunks = [[
            .init(id: UUID(), startTime: 0, endTime: 4, text: "Uma voz", speakerID: nil, confidence: nil),
            .init(id: UUID(), startTime: 4, endTime: 8, text: "Duas vozes", speakerID: nil, confidence: nil)
        ]] + Array(repeating: [], count: 21)
        var state = DiarizationCheckpoint(audioDuration: 1_300, expectedSpeakerCount: nil)
        state.windows = [.init(index: 0, segments: [
            .init(speakerID: speakerID, startTime: 0, endTime: 6, confidence: 1),
            .init(speakerID: other, startTime: 6, endTime: 10, confidence: 1)
        ])]
        crossing.diarizationData = try JSONEncoder.prometheusCloudEncoder.encode(state)
        crossing.diarizationComplete = true
        let aligned = MacDiarizationPresentation.transcript(in: crossing)
        precondition(aligned.segments[0].speakerID == speakerID)
        precondition(aligned.segments[1].speakerID == nil) // frase cruza duas vozes
        precondition(aligned.segments.map(\.text) == crossing.transcript.segments.map(\.text))
        // Somente uma correção explícita pode tratar esses dois grupos como a mesma voz.
        var crossingReview = try MacSpeakerReview(checkpoint: crossing)
        try crossingReview.merge(speakerID, into: other, checkpoint: crossing)
        crossing.speakerReviewData = try JSONEncoder.prometheusCloudEncoder.encode(crossingReview)
        let reviewedCrossing = MacDiarizationPresentation.transcript(in: crossing)
        precondition(reviewedCrossing.segments.allSatisfy { $0.speakerID == other })
        precondition(reviewedCrossing.segments.map(\.text) == aligned.segments.map(\.text))
        crossing.speakerReviewData = nil
        state.windows = [.init(index: 0, segments: Array(repeating:
            .init(speakerID: speakerID, startTime: 0, endTime: 2, confidence: 1), count: 3))]
        crossing.diarizationData = try JSONEncoder.prometheusCloudEncoder.encode(state)
        let duplicateEvidence = MacDiarizationPresentation.transcript(in: crossing)
        precondition(duplicateEvidence.segments[0].speakerID == nil)
        let wire = CloudMacTranscription(schemaVersion: 2, recordingID: envelope.id, sourceTranscriptID: nil,
            sourceAudio: audio, createdAt: .now, transcript: crossing.transcript, analysis: crossing.analysis)
        let encoded = try JSONEncoder.prometheusCloudEncoder.encode(wire)
        let object = try JSONSerialization.jsonObject(with: encoded) as! [String: Any]
        precondition(object["diarizationData"] == nil && object["speakerNames"] == nil)
        let reviewedWire = CloudMacTranscription(schemaVersion: 2, recordingID: envelope.id, sourceTranscriptID: nil,
            sourceAudio: audio, createdAt: .now, transcript: finalReview.transcript, analysis: finalReview.analysis)
        let reviewedObject = try JSONSerialization.jsonObject(with: JSONEncoder.prometheusCloudEncoder.encode(reviewedWire)) as! [String: Any]
        precondition(reviewedObject["speakerReviewData"] == nil && reviewedObject["speakerReviewUndo"] == nil)
        precondition(reviewedWire.transcript.segments.allSatisfy { $0.speakerID == nil })
        precondition(wire.transcript.segments.allSatisfy { $0.speakerID == nil })
        let publication = try MacSpeakerPublication.make(from: finalReview)
        let repeatedPublication = try MacSpeakerPublication.make(from: finalReview)
        precondition(publication.id == repeatedPublication.id && publication.revisionID == repeatedPublication.revisionID)
        precondition(publication.id != finalReview.transcriptID && publication.hasOriginalContent(finalReview.transcript))
        precondition(publication.speakers?.contains { $0.id == newSpeaker && $0.displayName == "Ana" } == true)
        precondition(publication.transcript.segments.prefix(3).allSatisfy { $0.speakerID == newSpeaker })
        precondition(publication.isValid(for: envelope.id, audio: audio, transcriptID: nil))
        let publicationObject = try JSONSerialization.jsonObject(with: JSONEncoder.prometheusCloudEncoder.encode(publication)) as! [String: Any]
        precondition(publicationObject["diarizationData"] == nil && publicationObject["speakerReviewData"] == nil
            && publicationObject["speakerReviewUndo"] == nil && publicationObject["speakerProfiles"] == nil)
        var renamedSnapshot = finalReview
        renamedSnapshot.speakerNames?[newSpeaker] = "Outro nome"
        let renamedPublication = try MacSpeakerPublication.make(from: renamedSnapshot)
        precondition(renamedPublication.id != publication.id && renamedPublication.revisionID != publication.revisionID)
        precondition(renamedPublication.analysis == publication.analysis) // Mesmo resumo, confirmação diferente.
        var analyzedSnapshot = finalReview
        analyzedSnapshot.analysis = .init(id: UUID(), summary: "Outra análise", items: [])
        let analyzedPublication = try MacSpeakerPublication.make(from: analyzedSnapshot)
        precondition(analyzedPublication.id == publication.id && analyzedPublication.revisionID != publication.revisionID)
        let publicationQueue = MacTranscriptionDelivery(root: root.appendingPathComponent("publication"))
        _ = try await publicationQueue.enqueue(publication)
        _ = try await publicationQueue.enqueue(renamedPublication)
        try await publicationQueue.acknowledge(publication)
        let pendingReview = try await publicationQueue.entries()
        precondition(pendingReview.count == 1 && pendingReview[0].version.id == renamedPublication.id && pendingReview[0].needsUpload)
        try await publicationQueue.acknowledge(renamedPublication)
        let repeatNeedsUpload = try await publicationQueue.enqueue(renamedPublication)
        precondition(!repeatNeedsUpload)
        var malformedSameID = renamedPublication
        malformedSameID.speakers = publication.speakers
        do { _ = try await publicationQueue.enqueue(malformedSameID); preconditionFailure("Nomes mudaram sem nova identidade") }
        catch MacTranscriptionError.invalidCheckpoint {}
        let reopenedPublication = try await MacTranscriptionDelivery(root: root.appendingPathComponent("publication")).entries()
        precondition(reopenedPublication[0].version.id == renamedPublication.id
            && reopenedPublication[0].version.transcript == renamedPublication.transcript
            && reopenedPublication[0].version.speakers == renamedPublication.speakers
            && reopenedPublication[0].version.analysis == renamedPublication.analysis && !reopenedPublication[0].needsUpload)
        var unsupportedCheckpoint = finalReview
        unsupportedCheckpoint.diarizationComplete = false
        rejects { _ = try MacSpeakerPublication.make(from: unsupportedCheckpoint) }
        let finalHash = SHA256.hash(data: try Data(contentsOf: url))
        precondition(finalHash == originalHash)
        let automaticStore = MacTranscriptionStore(root: root.appendingPathComponent("automatic"))
        var automaticSource = checkpoint
        automaticSource.analysis = nil
        try await automaticStore.save(automaticSource)
        let summary = PlannedAutomaticSummary()
        let phases = AutomaticStepProbe()
        let failedVoices = PlannedMacSpeakers(failSecond: true)
        do {
            _ = try await MacAutomaticEnrichmentEngine(analyzer: summary, speakerIdentifier: failedVoices)
                .enrich(envelope: envelope, url: url, store: automaticStore, profile: .quality,
                    progress: { await phases.record($0) })
            preconditionFailure("Ignorou falha na etapa de vozes")
        } catch let error as URLError { precondition(error.code == .cannotDecodeContentData) }
        let failedPhases = await phases.recorded()
        precondition(failedPhases == [.summary, .speakers])
        let afterFailure = try await automaticStore.load(for: envelope)!
        precondition(afterFailure.analysis != nil && afterFailure.diarizationComplete == false)
        let autoEngine = MacAutomaticEnrichmentEngine(analyzer: summary, speakerIdentifier: PlannedMacSpeakers())
        let resumedPhases = AutomaticStepProbe()
        let automaticVersion = try await autoEngine.enrich(envelope: envelope, url: url, store: automaticStore, profile: .quality,
            progress: { await resumedPhases.record($0) })
        let resumedSteps = await resumedPhases.recorded()
        precondition(resumedSteps == [.speakers]) // Não anuncia/resume uma fase de resumo já salva.
        precondition(automaticVersion.analysis != nil && automaticVersion.speakers?.count == 4)
        _ = try await autoEngine.enrich(envelope: envelope, url: url, store: automaticStore, profile: .quality)
        let summaryCalls = await summary.calls()
        precondition(summaryCalls == 1) // Retomar/reabrir não gera o resumo outra vez.
        let unavailableStore = MacTranscriptionStore(root: root.appendingPathComponent("summary-unavailable"))
        try await unavailableStore.save(automaticSource)
        do {
            _ = try await MacAutomaticEnrichmentEngine(analyzer: PlannedAutomaticSummary(fail: true), speakerIdentifier: PlannedMacSpeakers())
                .enrich(envelope: envelope, url: url, store: unavailableStore, profile: .quality)
            preconditionFailure("Ignorou modelo indisponível")
        } catch let error as MacRefinementError {
            guard case .emptyTranscript = error else { throw error }
        }
        let withoutSummary = try await unavailableStore.load(for: envelope)!
        precondition(withoutSummary.diarizationComplete == true && withoutSummary.analysis == nil)
        let invalidStore = MacTranscriptionStore(root: root.appendingPathComponent("invalid-summary"))
        try await invalidStore.save(automaticSource)
        do {
            _ = try await MacAutomaticEnrichmentEngine(analyzer: PlannedAutomaticSummary(invalid: true), speakerIdentifier: PlannedMacSpeakers())
                .enrich(envelope: envelope, url: url, store: invalidStore, profile: .quality)
            preconditionFailure("Persistiu resumo inválido")
        } catch MacRefinementError.invalidOutput {}
        let afterInvalidSummary = try await invalidStore.load(for: envelope)!
        precondition(afterInvalidSummary.analysis == nil && afterInvalidSummary.isComplete
            && afterInvalidSummary.diarizationComplete == true && afterInvalidSummary.transcript == automaticSource.transcript)
        let repairStore = MacTranscriptionStore(root: root.appendingPathComponent("repair-summary"))
        var brokenSummary = complete
        let keptItem = CloudAnalysisItem(id: UUID(), kind: "keyPoint", text: "Fato", sourceTimestamp: 1, assignee: nil, dueDate: nil)
        brokenSummary.analysis = .init(id: UUID(), summary: "[]", items: [keptItem])
        try await repairStore.save(brokenSummary)
        let repairing = PlannedSummaryRepair()
        let repaired = try await MacAutomaticEnrichmentEngine(analyzer: repairing, speakerIdentifier: PlannedMacSpeakers())
            .enrich(envelope: envelope, url: url, store: repairStore, profile: .quality)
        let repairCalls = await repairing.repairs()
        precondition(repairCalls == 1 && repaired.analysis?.items == [keptItem])
        precondition(repaired.analysis?.summary == "Resumo reparado")
        let afterAutomaticBytes = try Data(contentsOf: url)
        precondition(SHA256.hash(data: afterAutomaticBytes) == originalHash)
        print("PASS: resumo/vozes automáticos independentes; retomada reaproveita resumo e janelas; reabrir não repete inferência; sem IA/microfone/nuvem reais.")
        print("PASS: captura/revisão; identidade estável da publicação; nome alterado cria versão; análise cria revisão; fila persistente e idempotente; confirmação antiga rejeitada; nomes protegidos por identidade; sem perfis/histórico no payload; originais preservados.")
    }
}
