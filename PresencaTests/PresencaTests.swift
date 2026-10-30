//
//  PresencaTests.swift
//  PresencaTests
//
//  Created by Miguel Bastos on 05/10/26.
//

import Foundation
import AVFAudio
import AppIntents
import SwiftData
import Testing
@testable import Prometheus

struct PresencaTests {

    @Test func macRefinementRoundTripKeepsItsSourceTranscriptVersion() throws {
        let recordingID = UUID()
        let transcriptID = UUID()
        let analysisID = UUID()
        let refinement = CloudMacRefinement(
            schemaVersion: CloudMacRefinement.currentSchemaVersion,
            id: UUID(),
            recordingID: recordingID,
            sourceTranscriptID: transcriptID,
            createdAt: Date(timeIntervalSince1970: 1_000),
            profileRaw: "quality",
            analysis: CloudMeetingAnalysis(
                id: analysisID,
                summary: "Decisão registrada.",
                items: [
                    CloudAnalysisItem(
                        id: UUID(),
                        kind: "decision",
                        text: "Aprovar o plano.",
                        sourceTimestamp: 12,
                        assignee: nil,
                        dueDate: nil
                    )
                ]
            ),
            engineVersion: "Apple Foundation Models • Mac"
        )

        let data = try JSONEncoder.prometheusCloudEncoder.encode(refinement)
        let restored = try JSONDecoder.prometheusCloudDecoder.decode(CloudMacRefinement.self, from: data)

        #expect(restored.recordingID == recordingID)
        #expect(restored.sourceTranscriptID == transcriptID)
        #expect(restored.analysis.id == analysisID)
    }

    @Test func macSpeakerEditsRoundTripOnlyNamesExistingSpeakerIDs() throws {
        let recordingID = UUID()
        let transcriptID = UUID()
        let speakerID = UUID()
        let edits = CloudMacSpeakerEdits(
            schemaVersion: CloudMacSpeakerEdits.currentSchemaVersion,
            id: UUID(),
            recordingID: recordingID,
            sourceTranscriptID: transcriptID,
            createdAt: Date(timeIntervalSince1970: 1_000),
            edits: [CloudSpeakerNameEdit(speakerID: speakerID, displayName: "Marina")]
        )

        let data = try JSONEncoder.prometheusCloudEncoder.encode(edits)
        let restored = try JSONDecoder.prometheusCloudDecoder.decode(CloudMacSpeakerEdits.self, from: data)

        #expect(restored.recordingID == recordingID)
        #expect(restored.sourceTranscriptID == transcriptID)
        #expect(restored.edits.map(\.speakerID) == [speakerID])
        #expect(restored.edits.map(\.displayName) == ["Marina"])
    }

    @Test @MainActor func cloudTransferPlanUsesPortableNamesInsteadOfSandboxPaths() throws {
        let temporary = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("prometheus-cloud-plan-\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: temporary) }
        try Data([0x01, 0x02, 0x03]).write(to: temporary)

        let recording = Recording(
            title: "Reunião no iPhone",
            createdAt: Date(timeIntervalSince1970: 100),
            duration: 12,
            originalAudioPath: temporary.path
        )
        recording.notes = "Dados e áudio devem chegar ao Mac."
        recording.audioAsset = AudioAsset(
            relativeFilePath: temporary.path,
            format: "m4a",
            fileSize: 3,
            duration: 12,
            checksum: RecordingFileManager.checksum(of: temporary)
        )

        let plan = try CloudRecordingTransferPlanner.plan(for: recording)

        #expect(plan.envelope.recordingID == recording.id)
        #expect(plan.envelope.notes == "Dados e áudio devem chegar ao Mac.")
        #expect(plan.envelope.audio.artifacts.map(\.remoteName) == ["audio.m4a"])
        #expect(plan.envelope.audio.artifacts.contains { !$0.remoteName.contains(temporary.path) })
        #expect(plan.uploads.first?.localURL == temporary)
    }

    @Test @MainActor func segmentedCloudTransferPlanIncludesManifestAndOnlyFinalizedSegments() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("prometheus-cloud-segments-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let segment = try AudioSegment(sequence: 1, fileName: "segment-00001.caf", firstSample: 0, lastSample: 99)
        try Data([0x10, 0x20]).write(to: root.appendingPathComponent(segment.fileName))
        try AtomicManifestWriter.write(
            CaptureManifest(sessionID: UUID(), sampleRate: 44_100, finalizedSegments: [segment]),
            to: root.appendingPathComponent("manifest.json")
        )

        let recording = Recording(title: "Segmentada", duration: 1, originalAudioPath: root.path)
        recording.audioAsset = AudioAsset(relativeFilePath: root.path, format: "caf-segments", duration: 1)
        let plan = try CloudRecordingTransferPlanner.plan(for: recording)

        #expect(plan.envelope.audio.artifacts.map(\.remoteName) == ["manifest.json", "segments/segment-00001.caf"])
    }

    @Test func organizerDraftsAreExplicitAndMinimizeMeetingData() {
        let dueDate = Date(timeIntervalSince1970: 1_000)
        let reminder = AppleOrganizerDraftPolicy.reminderDraft(
            kind: .actionItem,
            text: "  Enviar proposta revisada  ",
            dueDate: dueDate
        )
        #expect(reminder?.title == "Enviar proposta revisada")
        #expect(reminder?.dueDate == dueDate)
        #expect(AppleOrganizerDraftPolicy.reminderDraft(
            kind: .decision,
            text: "Aprovar proposta",
            dueDate: dueDate
        ) == nil)

        let event = AppleOrganizerDraftPolicy.calendarEventDraft(
            kind: .decision,
            text: "Revisão da proposta",
            startDate: dueDate,
            endDate: dueDate.addingTimeInterval(3_600)
        )
        #expect(event?.title == "Revisão da proposta")
        #expect(event?.endDate == dueDate.addingTimeInterval(3_600))
        #expect(AppleOrganizerDraftPolicy.calendarEventDraft(
            kind: .decision,
            text: "Revisão da proposta",
            startDate: dueDate,
            endDate: dueDate
        ) == nil)
    }

    @Test func organizerSuggestionsOnlyOfferEligibleItemsForExplicitReview() {
        let scheduledDate = Date(timeIntervalSince1970: 20_000)
        let fallbackDate = Date(timeIntervalSince1970: 30_000)
        let actionID = UUID()
        let decisionID = UUID()
        let sources = [
            AppleOrganizerSuggestionSource(
                id: actionID,
                kind: .actionItem,
                text: "Enviar proposta",
                dueDate: nil
            ),
            AppleOrganizerSuggestionSource(
                id: decisionID,
                kind: .decision,
                text: "Reunião de aprovação",
                dueDate: scheduledDate,
                organizer: .make(intent: "event", kind: "decision", quote: "Reunião de aprovação", dateText: nil,
                    startTimeText: nil, endTimeText: nil, location: nil, context: nil)
            ),
            AppleOrganizerSuggestionSource(
                id: UUID(),
                kind: .keyPoint,
                text: "O cliente pediu agilidade",
                dueDate: scheduledDate
            )
        ]

        let reminders = AppleOrganizerSuggestionPolicy.reminderSuggestions(
            from: sources,
            defaultDate: fallbackDate
        )
        #expect(reminders.count == 1)
        #expect(reminders.first?.id == actionID)
        #expect(reminders.first?.scheduledDate == fallbackDate)
        #expect(reminders.first?.usesSuggestedDate == true)

        let events = AppleOrganizerSuggestionPolicy.calendarSuggestions(
            from: sources,
            defaultStartDate: fallbackDate
        )
        #expect(events.count == 1)
        #expect(!events.map(\.id).contains(actionID))
        #expect(events.map(\.id).contains(decisionID))
        #expect(events.first(where: { $0.id == decisionID })?.usesSuggestedDate == false)

        let reminderDrafts = AppleOrganizerSuggestionPolicy.reminderDrafts(from: reminders)
        #expect(reminderDrafts.map(\.title) == ["Enviar proposta"])
        #expect(reminderDrafts.first?.dueDate == fallbackDate)
    }

    @Test func localSearchExplainsTheFirstMatchAndKeepsTranscriptTiming() {
        let snapshot = MeetingSearchSnapshot(
            title: "Reunião de produto",
            notes: "",
            summaries: ["Aprovação da proposta registrada."],
            transcriptExcerpts: [
                .init(text: "Vamos confirmar a entrega na quinta-feira.", startTime: 755)
            ]
        )

        let transcriptMatch = MeetingSearchPolicy.firstMatch(in: snapshot, query: "entrega")
        #expect(transcriptMatch?.source == .transcript)
        #expect(transcriptMatch?.sourceTimestamp == 755)
        #expect(transcriptMatch?.excerpt.localizedCaseInsensitiveContains("entrega") == true)

        let titleMatch = MeetingSearchPolicy.firstMatch(in: snapshot, query: "produto")
        #expect(titleMatch?.source == .title)
        #expect(titleMatch?.sourceTimestamp == nil)
    }

    @Test func localSearchFallsBackToTheConsolidatedTranscriptText() {
        let snapshot = MeetingSearchSnapshot(
            title: "Reunião",
            notes: "",
            summaries: [],
            transcriptExcerpts: [
                .init(text: "Trecho segmentado sem a evidência.", startTime: 120),
                .init(text: "Transcrição legada: contrato aprovado para assinatura.")
            ]
        )

        let match = MeetingSearchPolicy.firstMatch(in: snapshot, query: "contrato")
        #expect(match?.source == .transcript)
        #expect(match?.sourceTimestamp == nil)
        #expect(match?.excerpt.localizedCaseInsensitiveContains("contrato") == true)
    }

    @Test func transcriptSearchPlaybackPositionIsClampedWithoutStartingAudio() {
        #expect(SearchPlaybackPositionPolicy.position(for: 755, duration: 600) == 600)
        #expect(SearchPlaybackPositionPolicy.position(for: -1, duration: 600) == 0)
        #expect(SearchPlaybackPositionPolicy.position(for: nil, duration: 600) == nil)
    }

    @Test func recordingIntentsRunInTheForegroundOnTheUnlockedDevice() {
        #expect(StartRecordingAppIntent.supportedModes == .foreground(.immediate))
        #expect(PauseRecordingAppIntent.supportedModes == .foreground(.immediate))
        #expect(ResumeRecordingAppIntent.supportedModes == .foreground(.immediate))
        #expect(StartRecordingAppIntent.authenticationPolicy == .requiresLocalDeviceAuthentication)
        #expect(PauseRecordingAppIntent.authenticationPolicy == .requiresLocalDeviceAuthentication)
        #expect(ResumeRecordingAppIntent.authenticationPolicy == .requiresLocalDeviceAuthentication)
        #expect(ReviewMeetingSuggestionsIntent.supportedModes == .foreground(.immediate))
        #expect(ReviewMeetingSuggestionsIntent.authenticationPolicy == .requiresLocalDeviceAuthentication)
        #expect(PrometheusAppShortcuts.appShortcuts.count == 4)
    }

    @Test func audioEngineCaptureRequiresAnExplicitDiagnosticArgument() {
        #expect(CaptureBackend.fromLaunchArguments(["Prometheus"]) == .m4aRecorder)
        #expect(CaptureBackend.fromLaunchArguments([
            "Prometheus", "-audioEngineCapture"
        ]) == .audioEngineSegments)
    }

    @Test func audioEngineInputLevelMapsSilenceAndSpeechToTheVisualRange() {
        #expect(AudioInputLevelMeter.normalizedLevel(rms: 0) < 0.04)
        #expect(AudioInputLevelMeter.normalizedLevel(rms: 0.02) > 0.1)
        #expect(AudioInputLevelMeter.normalizedLevel(rms: 1) == 1)
    }

    @Test func captureManifestCheckpointKeepsTheFinalTimeline() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PrometheusManifestCheckpoint-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("manifest.json")
        let sessionID = UUID()
        let firstSegment = try AudioSegment(
            sequence: 1,
            fileName: "segment-00001.caf",
            firstSample: 0,
            lastSample: 9
        )
        let secondSegment = try AudioSegment(
            sequence: 2,
            fileName: "segment-00002.caf",
            firstSample: 10,
            lastSample: 19
        )
        let checkpoint = CaptureManifestCheckpoint(destination: destination)
        await checkpoint.schedule(
            CaptureManifest(sessionID: sessionID, sampleRate: 44_100, finalizedSegments: [firstSegment])
        )
        try await checkpoint.flush(
            CaptureManifest(sessionID: sessionID, sampleRate: 44_100, finalizedSegments: [firstSegment, secondSegment])
        )
        await checkpoint.schedule(
            CaptureManifest(sessionID: sessionID, sampleRate: 44_100, finalizedSegments: [firstSegment])
        )

        let saved = try AtomicManifestWriter.read(from: destination)
        #expect(saved.finalizedSegments == [firstSegment, secondSegment])
    }

    @Test func transcriptionBenchmarkPersistsOnlyTechnicalMetrics() throws {
        let report = TranscriptionBenchmarkReporter.Report(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
            finishedAt: Date(timeIntervalSince1970: 1_000),
            outcome: .completed,
            requestedLanguageIdentifier: "pt-BR",
            resolvedLanguageIdentifier: "pt-BR",
            profile: .balanced,
            audioDurationSeconds: 600,
            elapsedProcessingSeconds: 120,
            expectedChunkCount: 10,
            completedChunkCount: 10,
            transcriptSegmentCount: 42,
            diarizationCompleted: true,
            transcriptionEngine: "SFSpeechRecognizer on-device",
            failureDiagnostic: nil
        )

        let data = try TranscriptionBenchmarkReporter.encoded(report)
        let json = try #require(String(data: data, encoding: .utf8))
        #expect(!json.contains("reunião confidencial"))
        #expect(!json.contains("/var/mobile/Containers"))
        #expect(!json.contains("participante"))

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PrometheusBenchmarkTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = try TranscriptionBenchmarkReporter.persist(report, in: directory)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(
            TranscriptionBenchmarkReporter.Report.self,
            from: Data(contentsOf: url)
        )

        #expect(decoded == report)
        #expect(decoded.coverage == 1)
        #expect(decoded.realTimeFactor == 0.2)
    }

    @Test func transcriptionBenchmarkRetentionRemainsBounded() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PrometheusBenchmarkRetention-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        for offset in 0..<3 {
            let report = TranscriptionBenchmarkReporter.Report(
                finishedAt: Date(timeIntervalSince1970: TimeInterval(offset)),
                outcome: .failed,
                requestedLanguageIdentifier: "pt-BR",
                resolvedLanguageIdentifier: nil,
                profile: .efficient,
                audioDurationSeconds: 60,
                elapsedProcessingSeconds: 30,
                expectedChunkCount: 1,
                completedChunkCount: 0,
                transcriptSegmentCount: 0,
                diarizationCompleted: false,
                transcriptionEngine: nil,
                failureDiagnostic: .timedOut
            )
            _ = try TranscriptionBenchmarkReporter.persist(report, in: directory)
        }

        try TranscriptionBenchmarkReporter.trimReports(in: directory, maximumCount: 2)
        let reports = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        #expect(reports.count == 2)
    }

    @Test func diarizationBenchmarkPersistsOnlyTechnicalMetrics() throws {
        let report = DiarizationBenchmarkReporter.Report(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!,
            finishedAt: Date(timeIntervalSince1970: 2_000),
            outcome: .completed,
            profile: .quality,
            diarizationProvider: .init(name: "Provider de teste", version: "1"),
            scenario: .thirtyMinutes,
            audioDurationSeconds: 1_200,
            elapsedProcessingSeconds: 300,
            expectedWindowCount: 2,
            completedWindowCount: 2,
            expectedSpeakerCount: 4,
            detectedSpeakerCount: 4,
            continuity: .init(
                speakerProfileCount: 4,
                adjacentWindowBoundaryCount: 1,
                boundariesWithSharedSpeakerCount: 1,
                windowSpeakerCounts: [3, 4]
            ),
            resources: .init(
                peakResidentMemoryBytes: 123_456,
                peakCPUPercent: 77.5,
                highestThermalState: .fair,
                initialBatteryLevel: 0.8,
                finalBatteryLevel: 0.7
            ),
            failureDiagnostic: nil
        )

        let data = try DiarizationBenchmarkReporter.encoded(report)
        let json = try #require(String(data: data, encoding: .utf8))
        #expect(!json.contains("reunião confidencial"))
        #expect(!json.contains("/var/mobile/Containers"))
        #expect(!json.contains("participante"))
        #expect(json.contains("Provider de teste"))
        #expect(report.coverage == 1)
        #expect(report.realTimeFactor == 0.25)
        #expect(report.speakerCountDifference == 0)
        #expect(report.continuity.boundaryContinuityCoverage == 1)
        #expect(report.continuity.maximumWindowSpeakerCount == 4)
        #expect(report.scenarioDurationStatus == .incompleteDuration)

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PrometheusDiarizationBenchmark-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = try DiarizationBenchmarkReporter.persist(report, in: directory)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(
            DiarizationBenchmarkReporter.Report.self,
            from: Data(contentsOf: url)
        )
        #expect(decoded == report)
    }

    @Test func diarizationBenchmarkClassifiesStableFailures() {
        #expect(DiarizationBenchmarkReporter.FailureDiagnostic.classify(
            OnDeviceDiarizationError.modelsUnavailable
        ) == .modelsUnavailable)
        #expect(DiarizationBenchmarkReporter.FailureDiagnostic.classify(
            OnDeviceDiarizationError.noSpeech
        ) == .noSpeech)
    }

    @Test func diarizationBenchmarkTracksOnlyAggregateWindowContinuity() {
        let first = UUID()
        let second = UUID()
        var checkpoint = DiarizationCheckpoint(
            audioDuration: 1_200,
            expectedSpeakerCount: nil
        )
        checkpoint.speakerProfiles = [
            first.uuidString: [0.1],
            second.uuidString: [0.2]
        ]
        checkpoint.windows = [
            .init(index: 0, segments: [
                .init(speakerID: first, startTime: 0, endTime: 600, confidence: 0.9)
            ]),
            .init(index: 1, segments: [
                .init(speakerID: first, startTime: 600, endTime: 900, confidence: 0.9),
                .init(speakerID: second, startTime: 900, endTime: 1_200, confidence: 0.9)
            ])
        ]

        let metrics = DiarizationBenchmarkReporter.ContinuityMetrics.from(
            checkpoint: checkpoint
        )
        #expect(metrics.speakerProfileCount == 2)
        #expect(metrics.adjacentWindowBoundaryCount == 1)
        #expect(metrics.boundariesWithSharedSpeakerCount == 1)
        #expect(metrics.boundaryContinuityCoverage == 1)
        #expect(metrics.windowSpeakerCounts == [1, 2])
        #expect(metrics.maximumWindowSpeakerCount == 2)
    }

    @Test func diarizationBenchmarkScenarioRequiresThePlannedDuration() {
        #expect(DiarizationBenchmarkReporter.Scenario.fiveMinutes.plannedDuration == 300)
        #expect(DiarizationBenchmarkReporter.Scenario.oneTwentyMinutes.toleratedShortfall == 120)
        #expect(DiarizationBenchmarkReporter.Scenario.fromLaunchArguments([
            "Prometheus", "-diarizationBenchmarkScenario", "60m"
        ]) == .sixtyMinutes)
        #expect(DiarizationBenchmarkReporter.Scenario.fromLaunchArguments([
            "Prometheus", "-diarizationBenchmarkScenario"
        ]) == nil)
        #expect(DiarizationBenchmarkReporter.Scenario.referenceSpeakerCount(
            from: [
                "Prometheus",
                "-diarizationBenchmarkReferenceSpeakers", "4"
            ]
        ) == 4)
        #expect(DiarizationBenchmarkReporter.Scenario.referenceSpeakerCount(
            from: [
                "Prometheus",
                "-diarizationBenchmarkReferenceSpeakers", "0"
            ]
        ) == nil)
    }

    @Test func diarizationBenchmarkLoadsOnlyCurrentReportsAndEvaluatesTechnicalEvidence() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PrometheusDiarizationEvidence-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let resources = DiarizationBenchmarkReporter.ResourceMetrics(
            peakResidentMemoryBytes: 100,
            peakCPUPercent: 10,
            highestThermalState: .nominal,
            initialBatteryLevel: nil,
            finalBatteryLevel: nil
        )
        let completed = DiarizationBenchmarkReporter.Report(
            finishedAt: Date(timeIntervalSince1970: 2_000),
            outcome: .completed,
            profile: .balanced,
            scenario: .fiveMinutes,
            audioDurationSeconds: 300,
            elapsedProcessingSeconds: 40,
            expectedWindowCount: 1,
            completedWindowCount: 1,
            expectedSpeakerCount: 2,
            detectedSpeakerCount: 2,
            continuity: .init(
                speakerProfileCount: 2,
                adjacentWindowBoundaryCount: 0,
                boundariesWithSharedSpeakerCount: 0
            ),
            resources: resources,
            failureDiagnostic: nil
        )
        let incomplete = DiarizationBenchmarkReporter.Report(
            finishedAt: Date(timeIntervalSince1970: 1_000),
            outcome: .failed,
            profile: .balanced,
            scenario: .thirtyMinutes,
            audioDurationSeconds: 600,
            elapsedProcessingSeconds: 40,
            expectedWindowCount: 1,
            completedWindowCount: 0,
            expectedSpeakerCount: nil,
            detectedSpeakerCount: 0,
            continuity: .init(
                speakerProfileCount: 0,
                adjacentWindowBoundaryCount: 0,
                boundariesWithSharedSpeakerCount: 0
            ),
            resources: resources,
            failureDiagnostic: .unavailable
        )
        let missingReference = DiarizationBenchmarkReporter.Report(
            finishedAt: Date(timeIntervalSince1970: 3_000),
            outcome: .completed,
            profile: .balanced,
            scenario: .oneTwentyMinutes,
            audioDurationSeconds: 7_200,
            elapsedProcessingSeconds: 40,
            expectedWindowCount: 12,
            completedWindowCount: 12,
            expectedSpeakerCount: nil,
            detectedSpeakerCount: 3,
            continuity: .init(
                speakerProfileCount: 3,
                adjacentWindowBoundaryCount: 11,
                boundariesWithSharedSpeakerCount: 11
            ),
            resources: resources,
            failureDiagnostic: nil
        )
        let countMismatch = DiarizationBenchmarkReporter.Report(
            finishedAt: Date(timeIntervalSince1970: 4_000),
            outcome: .completed,
            profile: .balanced,
            scenario: .sixtyMinutes,
            audioDurationSeconds: 3_600,
            elapsedProcessingSeconds: 40,
            expectedWindowCount: 6,
            completedWindowCount: 6,
            expectedSpeakerCount: 4,
            detectedSpeakerCount: 3,
            continuity: .init(
                speakerProfileCount: 3,
                adjacentWindowBoundaryCount: 5,
                boundariesWithSharedSpeakerCount: 5
            ),
            resources: resources,
            failureDiagnostic: nil
        )
        _ = try DiarizationBenchmarkReporter.persist(completed, in: directory)
        _ = try DiarizationBenchmarkReporter.persist(incomplete, in: directory)
        _ = try DiarizationBenchmarkReporter.persist(missingReference, in: directory)
        _ = try DiarizationBenchmarkReporter.persist(countMismatch, in: directory)
        try Data("not a report".utf8).write(to: directory.appendingPathComponent("corrupted.json"))

        let loaded = try DiarizationBenchmarkReporter.loadReports(in: directory)
        #expect(loaded == [countMismatch, missingReference, completed, incomplete])

        let evidence = DiarizationBenchmarkReporter.evaluateScenarioEvidence(reports: loaded)
        #expect(evidence.first { $0.scenario == .fiveMinutes }?.state == .readyForTechnicalReview)
        #expect(evidence.first { $0.scenario == .fiveMinutes }?.completedAttemptCount == 1)
        #expect(evidence.first { $0.scenario == .thirtyMinutes }?.state == .incomplete)
        #expect(evidence.first { $0.scenario == .sixtyMinutes }?.state == .speakerCountMismatch)
        #expect(evidence.first { $0.scenario == .sixtyMinutes }?.latestSpeakerCountDifference == -1)
        #expect(evidence.first { $0.scenario == .oneTwentyMinutes }?.state == .missingSpeakerReference)
    }

    @Test func macFallbackStartsThirtyMinutesLater() {
        let reference = Date(timeIntervalSince1970: 1_000)
        #expect(RecordingPolicy.fallbackDate(from: reference) == reference.addingTimeInterval(30 * 60))
    }

    @Test func processingWatchdogIsBoundedAndExpiresAfterInactivity() {
        #expect(ProcessingJobWatchdogPolicy.timeout(forAudioDuration: 0) == 5 * 60)
        #expect(ProcessingJobWatchdogPolicy.timeout(forAudioDuration: 10 * 60) == 10 * 60)
        #expect(ProcessingJobWatchdogPolicy.timeout(forAudioDuration: 4 * 60 * 60) == 20 * 60)

        let startedAt = Date(timeIntervalSince1970: 1_000)
        #expect(!ProcessingJobWatchdogPolicy.hasExpired(
            lastActivityAt: startedAt,
            audioDuration: 10 * 60,
            now: startedAt.addingTimeInterval(10 * 60 - 1)
        ))
        #expect(ProcessingJobWatchdogPolicy.hasExpired(
            lastActivityAt: startedAt,
            audioDuration: 10 * 60,
            now: startedAt.addingTimeInterval(10 * 60)
        ))
        let progressAt = startedAt.addingTimeInterval(9 * 60)
        #expect(!ProcessingJobWatchdogPolicy.hasExpired(
            lastActivityAt: progressAt,
            audioDuration: 10 * 60,
            now: startedAt.addingTimeInterval(18 * 60)
        ))
        #expect(ProcessingJobWatchdogPolicy.hasExpired(
            lastActivityAt: progressAt,
            audioDuration: 10 * 60,
            now: startedAt.addingTimeInterval(19 * 60)
        ))
    }

    @Test func interruptedJobsUseTheSameBoundedAutomaticRetryPolicy() {
        #expect(ProcessingJobRecoveryPolicy.interruptedMessage.contains("interrompido"))
        #expect(ProcessingJobResumePolicy.shouldAutomaticallyResume(
            state: .failed,
            errorIsRetryable: true,
            pipelineVersion: TranscriptionPipelineVersion.current,
            automaticResumeAttempts: 2
        ))
        #expect(!ProcessingJobResumePolicy.shouldAutomaticallyResume(
            state: .failed,
            errorIsRetryable: true,
            pipelineVersion: TranscriptionPipelineVersion.current,
            automaticResumeAttempts: ProcessingJobResumePolicy.maximumAutomaticResumes
        ))
    }

    @Test func backgroundRequestMatchesTheSelectedProcessingSchedule() {
        #expect(BackgroundTranscriptionPolicy.automaticRequirements(for: .automatic)
            == .init(requiresExternalPower: false, requiresNetworkConnectivity: false))
        #expect(BackgroundTranscriptionPolicy.automaticRequirements(for: .whenCharging)
            == .init(requiresExternalPower: true, requiresNetworkConnectivity: false))
        #expect(BackgroundTranscriptionPolicy.automaticRequirements(for: .wifiAndCharging)
            == .init(requiresExternalPower: true, requiresNetworkConnectivity: true))
    }

    @Test func processingProfilesKeepTheirStoredValues() {
        #expect(ProcessingProfile(rawValue: "efficient") == .efficient)
        #expect(ProcessingProfile(rawValue: "balanced") == .balanced)
        #expect(ProcessingProfile(rawValue: "quality") == .quality)
    }

    @Test func efficientProfileDefersOptionalDiarization() {
        #expect(!ProcessingProfilePolicy.runsAutomaticDiarization(for: .efficient))
        #expect(ProcessingProfilePolicy.runsAutomaticDiarization(for: .balanced))
        #expect(ProcessingProfilePolicy.runsAutomaticDiarization(for: .quality))
    }

    @Test func durationFormattingSupportsLongMeetings() {
        #expect(timeString(65) == "01:05")
        #expect(timeString(3_661) == "1:01:01")
    }

    @Test func playbackTimelineClampsSeekingAndReportsRemainingTime() {
        #expect(PlaybackTimeline.clampedPosition(-10, duration: 90) == 0)
        #expect(PlaybackTimeline.clampedPosition(45, duration: 90) == 45)
        #expect(PlaybackTimeline.clampedPosition(120, duration: 90) == 90)
        #expect(PlaybackTimeline.remaining(position: 45, duration: 90) == 45)
        #expect(PlaybackTimeline.remaining(position: 120, duration: 90) == 0)
    }

    @Test func routeRemovalOnlyPausesWhenNoInputRemainsAvailable() {
        #expect(AudioRouteRecoveryPolicy.decision(inputWasRemoved: false, inputIsAvailable: false) == .continueRecording)
        #expect(AudioRouteRecoveryPolicy.decision(inputWasRemoved: true, inputIsAvailable: true) == .continueRecording)
        #expect(AudioRouteRecoveryPolicy.decision(inputWasRemoved: true, inputIsAvailable: false) == .pauseAndAwaitInput)
    }

    @Test func activeCaptureAlwaysTakesPriorityOverDerivedProcessing() {
        #expect(!RecordingPriorityPolicy.allowsProcessing(activeCapture: true))
        #expect(RecordingPriorityPolicy.allowsProcessing(activeCapture: false))
    }

    @Test func recoveredAudioMustBeResolvedBeforeStartingAnotherCapture() {
        #expect(!RecordingRecoveryPolicy.allowsNewCapture(hasRecoverableDraft: true))
        #expect(RecordingRecoveryPolicy.allowsNewCapture(hasRecoverableDraft: false))
    }

    @Test @MainActor func viewRecreationMustNotRecoverAnInMemoryRecording() {
        let liveStates: [RecordingEngine.EngineState] = [
            .requestingPermission, .recording, .paused, .interrupted
        ]
        for state in liveStates {
            #expect(!state.allowsLaunchRecovery)
        }
        #expect(RecordingEngine.EngineState.idle.allowsLaunchRecovery)
        #expect(RecordingEngine.EngineState.failed("Falha de captura").allowsLaunchRecovery)
    }

    @Test func userInitiatedProcessingUsesSafeForegroundFallback() {
        #expect(!BackgroundTranscriptionPolicy.continuedProcessingEnabled)
    }

    @Test @MainActor func recoveredDraftKeepsOneStableCaptureIdentity() {
        let sessionID = UUID(uuidString: "00000000-0000-0000-0000-000000000042")!
        let draft = RecordingDraft(
            url: URL(fileURLWithPath: "/tmp/recovered.m4a"),
            duration: 42,
            createdAt: Date(timeIntervalSince1970: 42),
            sessionID: sessionID
        )

        #expect(draft.sessionID == sessionID)
    }

    @Test func legacyAbsoluteAudioPathsResolveInsideTheCurrentApplicationSupportDirectory() {
        let legacyPath = "/var/mobile/Containers/Data/Application/OLD-ID/Library/Application Support/OriginalAudio/reuniao.m4a"
        let resolved = RecordingFileManager.resolvedURL(for: legacyPath)

        #expect(resolved.path.hasSuffix("Application Support/OriginalAudio/reuniao.m4a"))
        #expect(RecordingFileManager.persistentPath(for: resolved) == "OriginalAudio/reuniao.m4a")
    }

    @Test func analysisEvidenceOnlyUsesTranscriptTimestamps() {
        let evidence = [0.25, 42, 59.2]
        #expect(
            MeetingAnalysisEvidencePolicy.validTimestamp(
                42.8,
                evidenceTimestamps: evidence,
                audioDuration: 60
            ) == 42
        )
        #expect(
            MeetingAnalysisEvidencePolicy.validTimestamp(
                18,
                evidenceTimestamps: evidence,
                audioDuration: 60
            ) == nil
        )
        #expect(
            MeetingAnalysisEvidencePolicy.validTimestamp(
                -1,
                evidenceTimestamps: evidence,
                audioDuration: 60
            ) == nil
        )
        #expect(
            MeetingAnalysisEvidencePolicy.validTimestamp(
                1_165_440_600,
                evidenceTimestamps: evidence,
                audioDuration: 60
            ) == nil
        )
    }

    @Test func analysisEvaluationDropsUnanchoredCommitmentsAndDuplicates() {
        let evaluation = MeetingAnalysisQualityPolicy.evaluate(
            MeetingAnalysisDraft(
                summary: "  A equipe aprovou a proposta.  ",
                items: [
                    MeetingAnalysisItemDraft(
                        kind: .decision,
                        text: "  Aprovar a proposta  ",
                        sourceTimestamp: 42.4
                    ),
                    MeetingAnalysisItemDraft(
                        kind: .decision,
                        text: "aprovar a proposta",
                        sourceTimestamp: 42
                    ),
                    MeetingAnalysisItemDraft(
                        kind: .actionItem,
                        text: "Enviar o contrato",
                        sourceTimestamp: nil
                    ),
                    MeetingAnalysisItemDraft(
                        kind: .keyPoint,
                        text: "Risco de prazo",
                        sourceTimestamp: nil
                    )
                ]
            ),
            evidenceTimestamps: [0, 42, 90],
            audioDuration: 120
        )

        #expect(evaluation.hasUsableSummary)
        #expect(evaluation.draft.summary == "A equipe aprovou a proposta.")
        #expect(evaluation.draft.items.count == 2)
        #expect(evaluation.draft.items[0].sourceTimestamp == 42)
        #expect(evaluation.draft.items[1].kind == .keyPoint)
        #expect(evaluation.discardedItemCount == 2)
    }

    @Test func analysisEvaluationRejectsAnEmptySummary() {
        let evaluation = MeetingAnalysisQualityPolicy.evaluate(
            MeetingAnalysisDraft(summary: "  ", items: []),
            evidenceTimestamps: [0],
            audioDuration: 1
        )

        #expect(!evaluation.hasUsableSummary)
    }

    @Test func diarizationFailureNeverDiscardsCompletedTranscription() {
        #expect(
            DiarizationFallbackPolicy.shouldCompleteTranscript(
                after: OnDeviceDiarizationError.modelsUnavailable
            )
        )
        #expect(
            DiarizationFallbackPolicy.shouldCompleteTranscript(
                after: OnDeviceDiarizationError.noSpeech
            )
        )
        #expect(
            DiarizationFallbackPolicy.shouldCompleteTranscript(
                after: OnDeviceDiarizationError.unavailable
            )
        )
        #expect(
            !DiarizationFallbackPolicy.shouldCompleteTranscript(
                after: CancellationError()
            )
        )
        #expect(
            DiarizationFallbackPolicy.completionNotice(
                for: OnDeviceDiarizationError.modelsUnavailable
            ).contains("baixar os modelos locais")
        )
    }

    @Test func longAnalysisReductionStopsAndKeepsDistinctEvidence() {
        #expect(
            MeetingAnalysisReductionPolicy.shouldUseDeterministicMerge(
                pass: 0,
                inputCount: 4,
                outputCount: 4
            )
        )
        #expect(
            MeetingAnalysisReductionPolicy.shouldUseDeterministicMerge(
                pass: MeetingAnalysisReductionPolicy.maximumSynthesisPasses,
                inputCount: 4,
                outputCount: 1
            )
        )
        #expect(
            !MeetingAnalysisReductionPolicy.shouldUseDeterministicMerge(
                pass: 0,
                inputCount: 4,
                outputCount: 2
            )
        )

        let decision = MeetingAnalysisItemDraft(
            kind: .decision,
            text: "Aprovar o cronograma",
            sourceTimestamp: 42
        )
        let merged = MeetingAnalysisReductionPolicy.merge([
            MeetingAnalysisDraft(summary: "Primeiro bloco", items: [decision]),
            MeetingAnalysisDraft(summary: "Segundo bloco", items: [decision])
        ])

        #expect(merged.summary == "Primeiro bloco\n\nSegundo bloco")
        #expect(merged.items == [decision])
    }

    @Test func foundationModelOutputOnlyAcceptsKnownAnalysisKinds() {
        #expect(MeetingAnalysisOutputPolicy.maximumItemCount == 12)
        #expect(MeetingAnalysisOutputPolicy.accepts(kind: AnalysisItemKind.decision.rawValue))
        #expect(MeetingAnalysisOutputPolicy.accepts(kind: AnalysisItemKind.actionItem.rawValue))
        #expect(!MeetingAnalysisOutputPolicy.accepts(kind: "inventedKind"))
    }

    @Test func transcriptPresentationGroupsRecognitionFragmentsIntoReadableParagraphs() {
        let evidence = [
            TranscriptEvidence(startTime: 1, endTime: 1.2, text: "Oi"),
            TranscriptEvidence(startTime: 1.3, endTime: 1.5, text: "então"),
            TranscriptEvidence(startTime: 1.6, endTime: 1.8, text: "vamos"),
            TranscriptEvidence(startTime: 1.9, endTime: 2.1, text: "começar."),
            TranscriptEvidence(startTime: 7, endTime: 7.2, text: "Próximo"),
            TranscriptEvidence(startTime: 7.3, endTime: 7.5, text: "ponto")
        ]

        let paragraphs = TranscriptPresentation.paragraphs(from: evidence, start: 0)

        #expect(paragraphs.count == 2)
        #expect(paragraphs[0].text == "Oi então vamos começar.")
        #expect(paragraphs[0].startTime == 1)
        #expect(paragraphs[1].text == "Próximo ponto")
    }

    @Test func flowingTranscriptUsesPausesAndSpeakerChangesNotProcessingChunks() {
        let evidence = [
            TranscriptEvidence(startTime: 0, endTime: 1, text: "Bom dia", speakerName: "Miguel"),
            TranscriptEvidence(startTime: 1.1, endTime: 2, text: "pessoal.", speakerName: "Miguel"),
            TranscriptEvidence(startTime: 2.1, endTime: 3, text: "Vamos começar.", speakerName: "Ana"),
            TranscriptEvidence(startTime: 8, endTime: 9, text: "Próximo assunto.", speakerName: "Ana")
        ]

        let paragraphs = TranscriptPresentation.flowingParagraphs(from: evidence)

        #expect(paragraphs.map(\.text) == [
            "Bom dia pessoal.",
            "Vamos começar.",
            "Próximo assunto."
        ])
        #expect(paragraphs.map(\.speakerName) == ["Miguel", "Ana", "Ana"])
    }

    @Test func transcriptPresentationKeepsFourHoursInFiniteFiveMinuteWindows() {
        let duration: TimeInterval = 4 * 60 * 60
        #expect(TranscriptPresentation.windowCount(totalDuration: duration) == 48)
        #expect(
            TranscriptPresentation.normalizedWindowStart(14_390, totalDuration: duration)
                == 14_100
        )
    }

    @Test func transcriptPresentationDoesNotMixDifferentVoicesWithTheSameName() {
        let first = UUID()
        let second = UUID()
        let evidence = [
            TranscriptEvidence(startTime: 0, endTime: 1, text: "Primeira pessoa.", speakerName: "Alex", speakerID: first),
            TranscriptEvidence(startTime: 1.1, endTime: 2, text: "Segunda pessoa.", speakerName: "Alex", speakerID: second),
            TranscriptEvidence(startTime: 2.1, endTime: 3, text: "Continuou.", speakerName: "Alex", speakerID: second)
        ]
        let flowing = TranscriptPresentation.flowingParagraphs(from: evidence)
        #expect(flowing.count == 2 && flowing.map(\.speakerID) == [first, second])
        #expect(flowing[1].text == "Segunda pessoa. Continuou.")
        let windowed = TranscriptPresentation.paragraphs(from: evidence, start: 0)
        #expect(windowed.count == 2 && windowed.map(\.speakerID) == [first, second])
    }

    @Test func shortTranscriptsStayInOneWindow() {
        #expect(TranscriptPresentation.windowCount(totalDuration: 14) == 1)
        #expect(TranscriptPresentation.normalizedWindowStart(12, totalDuration: 14) == 0)
    }

    @Test func resultKindsPreserveInitialAndRefinedHistory() {
        #expect(ResultKind.initial.rawValue == "initial")
        #expect(ResultKind.refined.rawValue == "refined")
    }

    @Test func markdownExportKeepsEvidenceAndDoesNotRequireNetwork() {
        let snapshot = MeetingExportSnapshot(
            recordingID: UUID(),
            title: "Reunião de produto",
            createdAt: Date(timeIntervalSince1970: 1_000),
            duration: 65,
            originalAudioURL: URL(fileURLWithPath: "/tmp/original.m4a"),
            transcriptLanguageIdentifier: "pt-BR",
            transcript: "Vamos lançar em novembro.",
            transcriptSegments: [
                .init(startTime: 42, endTime: 47, text: "Vamos lançar em novembro.", speaker: "Miguel")
            ],
            notes: "Validar cronograma.",
            summary: "A equipe decidiu lançar em novembro.",
            analysisItems: [
                .init(kind: "Decisões", text: "Lançar em novembro.", sourceTimestamp: 42, assignee: nil, dueDate: nil)
            ]
        )

        let markdown = MeetingExportBuilder.markdown(for: snapshot)

        #expect(markdown.contains("## Resumo"))
        #expect(markdown.contains("[00:42] Miguel: Vamos lançar em novembro."))
        #expect(markdown.contains("**Decisões** (00:42): Lançar em novembro."))
        #expect(markdown.contains("## Notas"))
    }

    @Test @MainActor func exportUsesOnlyAnalysisBackedByTheExportedTranscript() {
        let recording = Recording(
            title: "Reunião",
            createdAt: Date(timeIntervalSince1970: 1_000),
            duration: 60,
            originalAudioPath: "OriginalAudio/meeting.m4a"
        )
        let previousTranscript = Transcript(
            languageIdentifier: "pt-BR",
            engine: "Apple Speech",
            engineVersion: "1",
            text: "Versão anterior"
        )
        previousTranscript.createdAt = Date(timeIntervalSince1970: 1_001)
        let currentTranscript = Transcript(
            languageIdentifier: "pt-BR",
            engine: "Apple Speech",
            engineVersion: "1",
            text: "Versão atual"
        )
        currentTranscript.createdAt = Date(timeIntervalSince1970: 1_002)
        previousTranscript.recording = recording
        currentTranscript.recording = recording
        recording.transcripts = [previousTranscript, currentTranscript]

        let currentAnalysis = MeetingAnalysis(
            summary: "Resumo da versão atual",
            sourceTranscriptID: currentTranscript.id
        )
        currentAnalysis.createdAt = Date(timeIntervalSince1970: 1_003)
        currentAnalysis.recording = recording
        let staleAnalysis = MeetingAnalysis(
            summary: "Resumo que não deve ser exportado",
            sourceTranscriptID: previousTranscript.id
        )
        // Mesmo uma análise antiga criada depois não pode substituir a que
        // corresponde ao texto a ser exportado.
        staleAnalysis.createdAt = Date(timeIntervalSince1970: 1_004)
        staleAnalysis.recording = recording
        recording.analyses = [currentAnalysis, staleAnalysis]

        let snapshot = MeetingExportSnapshot.make(from: recording)

        #expect(snapshot.transcript == "Versão atual")
        #expect(snapshot.summary == "Resumo da versão atual")
    }

    @Test func audioExportCopiesTheOriginalWithoutChangingIt() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let original = directory.appendingPathComponent("original.m4a")
        let originalData = Data("original local audio".utf8)
        try originalData.write(to: original)
        let snapshot = MeetingExportSnapshot(
            recordingID: UUID(),
            title: "Cópia segura",
            createdAt: .now,
            duration: 1,
            originalAudioURL: original,
            transcriptLanguageIdentifier: nil,
            transcript: nil,
            transcriptSegments: [],
            notes: "",
            summary: nil,
            analysisItems: []
        )

        let exportsRoot = directory.appendingPathComponent(MeetingExportMaintenance.directoryName, isDirectory: true)
        let builder = MeetingExportBuilder(exportsRoot: exportsRoot)
        let export = try await builder.export(snapshot, as: .originalAudio)
        let secondExport = try await builder.export(snapshot, as: .originalAudio)

        #expect(try Data(contentsOf: original) == originalData)
        #expect(try Data(contentsOf: export) == originalData)
        #expect(export.pathExtension == "m4a")
        #expect(try Data(contentsOf: secondExport) == originalData)
        #expect(export != secondExport)
        #expect(secondExport.lastPathComponent.hasSuffix("-2.m4a"))
    }

    @Test func expiredTemporaryExportsAreRemovedWithoutTouchingRecentCopies() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
            .appendingPathComponent(MeetingExportMaintenance.directoryName, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }

        let expired = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let recent = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: expired, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: recent, withIntermediateDirectories: true)
        try Data("expired".utf8).write(to: expired.appendingPathComponent("meeting.txt"))
        try Data("recent".utf8).write(to: recent.appendingPathComponent("meeting.txt"))

        let now = Date(timeIntervalSince1970: 1_000_000)
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-MeetingExportMaintenance.retentionInterval - 1)],
            ofItemAtPath: expired.path
        )
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-60)],
            ofItemAtPath: recent.path
        )

        #expect(MeetingExportMaintenance.cleanupExpiredCopies(in: root, now: now) == 1)
        #expect(!FileManager.default.fileExists(atPath: expired.path))
        #expect(FileManager.default.fileExists(atPath: recent.path))
    }

    @Test @MainActor func completedTranscriptIsPreservedAsAnInitialProcessingResult() throws {
        let container = try ModelContainer(
            for: Recording.self,
            AudioAsset.self,
            Transcript.self,
            TranscriptSegment.self,
            Speaker.self,
            MeetingAnalysis.self,
            AnalysisItem.self,
            ProcessingJob.self,
            ProcessingResult.self,
            configurations: ModelConfiguration(
                isStoredInMemoryOnly: true,
                cloudKitDatabase: .none
            )
        )
        let context = ModelContext(container)
        let recording = Recording(
            title: "Reunião de teste",
            duration: 12,
            originalAudioPath: "/tmp/original.m4a"
        )
        let transcript = Transcript(
            languageIdentifier: "pt-BR",
            engine: "Apple Speech on-device",
            engineVersion: "iOS 27",
            text: "Decisão registrada"
        )
        transcript.recording = recording
        recording.transcripts.append(transcript)
        context.insert(recording)
        context.insert(transcript)

        let coordinator = ProcessingCoordinator()
        coordinator.restoreInitialResultIfNeeded(for: recording, in: context)

        #expect(recording.processingJobs.count == 1)
        #expect(recording.processingJobs[0].state == .completed)
        #expect(recording.processingJobs[0].results.count == 1)
        #expect(recording.processingJobs[0].results[0].kind == .initial)
        #expect(recording.processingJobs[0].results[0].transcript == "Decisão registrada")
        #expect(recording.processingJobs[0].results[0].sourceTranscriptID == transcript.id)
        #expect(recording.activeResultID == recording.processingJobs[0].results[0].id)
    }

    @Test @MainActor func incompleteProcessingCanBeResetWithoutChangingTheOriginalRecording() throws {
        let container = try ModelContainer(
            for: Recording.self,
            AudioAsset.self,
            Transcript.self,
            TranscriptSegment.self,
            Speaker.self,
            MeetingAnalysis.self,
            AnalysisItem.self,
            ProcessingJob.self,
            ProcessingResult.self,
            configurations: ModelConfiguration(
                isStoredInMemoryOnly: true,
                cloudKitDatabase: .none
            )
        )
        let context = ModelContext(container)
        let originalPath = "OriginalAudio/meeting.m4a"
        let recording = Recording(title: "Reunião", duration: 21 * 60, originalAudioPath: originalPath)
        let transcript = Transcript(languageIdentifier: "pt-BR", engine: "Apple Speech", engineVersion: "1", text: "Foi")
        let segment = TranscriptSegment(startTime: 0, endTime: 1, text: "Foi")
        let job = ProcessingJob(recording: recording, profile: .quality, shouldPreferMac: false)
        let result = ProcessingResult(kind: .initial, transcript: transcript.text, profile: .quality)
        let analysis = MeetingAnalysis(summary: "Resultado antigo", sourceTranscriptID: transcript.id)

        transcript.segments.append(segment)
        transcript.recording = recording
        recording.transcripts.append(transcript)
        result.sourceTranscriptID = transcript.id
        result.job = job
        job.results.append(result)
        recording.processingJobs.append(job)
        analysis.recording = recording
        recording.analyses.append(analysis)
        recording.activeResultID = result.id
        recording.detectedLanguageIdentifier = "pt-BR"
        context.insert(recording)
        context.insert(transcript)
        context.insert(segment)
        context.insert(job)
        context.insert(result)
        context.insert(analysis)
        try context.save()

        let coordinator = ProcessingCoordinator()
        #expect(coordinator.discardIncompleteDerivedData(for: recording, in: context))
        #expect(recording.originalAudioPath == originalPath)
        #expect(recording.processingJobs.isEmpty)
        #expect(recording.transcripts.isEmpty)
        #expect(recording.analyses.isEmpty)
        #expect(recording.activeResultID == nil)
        #expect(recording.detectedLanguageIdentifier == nil)
    }

    @Test @MainActor func detectedSpeakerRenameAppliesAcrossTheMeeting() throws {
        let container = try ModelContainer(
            for: Recording.self,
            AudioAsset.self,
            Transcript.self,
            TranscriptSegment.self,
            Speaker.self,
            MeetingAnalysis.self,
            AnalysisItem.self,
            ProcessingJob.self,
            ProcessingResult.self,
            configurations: ModelConfiguration(
                isStoredInMemoryOnly: true,
                cloudKitDatabase: .none
            )
        )
        let context = ModelContext(container)
        let recording = Recording(title: "Conversa", duration: 10, originalAudioPath: "/tmp/audio.m4a")
        let transcript = Transcript(languageIdentifier: "pt-BR", engine: "Apple", engineVersion: "1", text: "Olá")
        let segment = TranscriptSegment(startTime: 2, endTime: 3, text: "Olá")
        let speaker = Speaker(displayName: "Miguel", localLabel: "Falante 1")
        transcript.segments.append(segment)
        transcript.recording = recording
        speaker.recording = recording
        recording.transcripts.append(transcript)
        recording.speakers.append(speaker)
        context.insert(recording)
        context.insert(transcript)
        context.insert(segment)
        context.insert(speaker)

        segment.speakerID = speaker.id
        try context.save()

        #expect(recording.speakers.first?.displayName == "Miguel")
        #expect(transcript.segments.first?.speakerID == speaker.id)
        #expect(ParticipantAttributionPolicy.onDeviceDiarizationAvailable)
    }

    @Test func mergingDetectedSpeakersRemapsEveryMatchingTurn() {
        let source = UUID()
        let target = UUID()
        #expect(
            SpeakerIdentityPolicy.merging(source, source: source, target: target)
                == target
        )
        #expect(
            SpeakerIdentityPolicy.merging(nil, source: source, target: target)
                == nil
        )
    }

    @Test func reprocessingSpeakerAttributionWarnsBeforeReplacingManualNames() {
        #expect(!DiarizationRefreshPolicy.needsManualCorrectionWarning(
            displayNames: [""],
            hasManualCorrections: false
        ))
        #expect(DiarizationRefreshPolicy.needsManualCorrectionWarning(
            displayNames: ["Miguel"],
            hasManualCorrections: false
        ))
        #expect(DiarizationRefreshPolicy.needsManualCorrectionWarning(
            displayNames: [""],
            hasManualCorrections: true
        ))
    }

    @Test func changingExpectedSpeakerCountInvalidatesDiarization() {
        #expect(DiarizationConfigurationPolicy.requiresNewDiarization(
            previousSpeakerCount: nil,
            newSpeakerCount: 3
        ))
        #expect(!DiarizationConfigurationPolicy.requiresNewDiarization(
            previousSpeakerCount: 3,
            newSpeakerCount: 3
        ))
    }

    @Test func legacyExpectedSpeakerCountBecomesAMinimumConstraint() {
        #expect(DiarizationSpeakerConstraintPolicy.minimum(from: nil) == nil)
        #expect(DiarizationSpeakerConstraintPolicy.minimum(from: 0) == nil)
        #expect(DiarizationSpeakerConstraintPolicy.minimum(from: 4) == 4)
    }

    @Test func globalSpeakerMatchingCannotReuseAProfileInOneWindow() {
        let first = UUID().uuidString
        let second = UUID().uuidString
        let profiles: [String: [Float]] = [
            first: [1.0, 0.0],
            second: [0.0, 1.0]
        ]
        #expect(
            FluidAudioDiarizationProvider.bestMatch(
                for: [1.0, 0.0],
                profiles: profiles,
                excluding: [first]
            )?.id == second
        )
    }

    @Test func processingScheduleKeepsManualAsAnExplicitChoice() {
        #expect(ProcessingSchedule(rawValue: "manual") == .manual)
    }

    @Test @MainActor func automaticProcessingDefersForBatteryAndChargingPolicies() {
        let lowBattery = ProcessingResourceSnapshot(
            batteryLevel: 0.12,
            isOnExternalPower: false,
            isOnWiFi: true,
            lowPowerModeEnabled: false,
            thermalState: .nominal
        )
        let automatic = ProcessingPolicyConfiguration(schedule: .automatic, deferBelowTwentyPercent: true)
        #expect(ProcessingPolicyEngine.automaticReadiness(configuration: automatic, resources: lowBattery) == .deferred(.lowBattery))

        let notCharging = ProcessingResourceSnapshot(
            batteryLevel: 0.85,
            isOnExternalPower: false,
            isOnWiFi: true,
            lowPowerModeEnabled: false,
            thermalState: .nominal
        )
        let chargingOnly = ProcessingPolicyConfiguration(schedule: .whenCharging, deferBelowTwentyPercent: false)
        #expect(ProcessingPolicyEngine.automaticReadiness(configuration: chargingOnly, resources: notCharging) == .deferred(.externalPowerRequired))
    }

    @Test @MainActor func processNowStillRespectsSystemSafety() {
        let resources = ProcessingResourceSnapshot(
            batteryLevel: 0.08,
            isOnExternalPower: false,
            isOnWiFi: false,
            lowPowerModeEnabled: true,
            thermalState: .nominal
        )
        #expect(ProcessingPolicyEngine.manualReadiness(resources: resources) == .deferred(.lowPowerMode))
    }

    @Test func recordingStoragePolicyKeepsSafetyMargin() {
        #expect(!RecordingStoragePolicy.canStart(availableBytes: RecordingStoragePolicy.minimumAvailableBytes - 1))
        #expect(RecordingStoragePolicy.canStart(availableBytes: RecordingStoragePolicy.minimumAvailableBytes))
    }

    @Test func longAudioRejectsTriviallyShortTranscription() {
        #expect(!TranscriptionQualityPolicy.isUsable(
            text: "Oi",
            segmentCount: 1,
            audioDuration: 21 * 60
        ))
        #expect(TranscriptionQualityPolicy.isUsable(
            text: "Olá, vamos começar a revisar os próximos passos da reunião.",
            segmentCount: 2,
            audioDuration: 21 * 60
        ))
        #expect(TranscriptionQualityPolicy.isUsable(
            text: "Oi",
            segmentCount: 1,
            audioDuration: 10
        ))
    }

    @Test func transcriptionTimeoutIsBoundedAndScalesWithAudioDuration() {
        #expect(TranscriptionTimeoutPolicy.timeout(forAudioDuration: 10) == 30)
        #expect(TranscriptionTimeoutPolicy.timeout(forAudioDuration: 60) == 120)
        #expect(TranscriptionTimeoutPolicy.timeout(forAudioDuration: 10 * 60) == 3 * 60)
        #expect(TranscriptionTimeoutPolicy.timeout(forAudioDuration: .nan) == 30)
    }

    @Test @MainActor func audioFileDurationComesFromTheClosedFile() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("duration-test.caf")
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 1_000, channels: 1))
        let file = try AVAudioFile(
            forWriting: url,
            settings: format.settings,
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        )
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1_500))
        buffer.frameLength = 1_500
        try file.write(from: buffer)

        let expected = Double(buffer.frameLength) / file.processingFormat.sampleRate
        let measured = try #require(RecordingFileManager.duration(of: url))
        #expect(abs(measured - expected) < 0.001)
    }

    @Test @MainActor func captureBenchmarkDocumentsTheActualM4APath() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let audioURL = directory.appendingPathComponent("original.m4a")
        let audioData = Data("local test audio".utf8)
        try audioData.write(to: audioURL)

        let sessionID = UUID()
        let initialRoute = CaptureBenchmarkRecorder.AudioRoute(
            input: .init(name: "Microfone do iPhone", type: "Built-In Microphone"),
            outputs: [.init(name: "iPhone", type: "Built-In Speaker")]
        )
        let benchmark = CaptureBenchmarkRecorder(
            enabled: true,
            outputDirectory: directory.appendingPathComponent("reports", isDirectory: true)
        )
        let resources = ResourceMonitor()
        benchmark.start(
            sessionID: sessionID,
            capture: .init(
                format: "AAC in MPEG-4 (.m4a)",
                sampleRate: 44_100,
                channelCount: 1,
                bitRate: 64_000
            ),
            resources: resources,
            route: initialRoute
        )
        benchmark.recordInterruption("Teste de rota", route: initialRoute)
        let checkpointURL = directory
            .appendingPathComponent("reports", isDirectory: true)
            .appendingPathComponent("capture-in-progress-\(sessionID.uuidString).json")
        #expect(FileManager.default.fileExists(atPath: checkpointURL.path))

        let reportURL = try benchmark.finish(
            recordingURL: audioURL,
            duration: 12.5,
            resources: resources,
            route: initialRoute
        )
        #expect(reportURL != nil)
        guard let reportURL else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let report = try decoder.decode(CaptureBenchmarkRecorder.Report.self, from: Data(contentsOf: reportURL))

        #expect(report.schemaVersion == 8)
        #expect(report.sessionID == sessionID)
        #expect(report.capture.format == "AAC in MPEG-4 (.m4a)")
        #expect(report.audio.fileName == "original.m4a")
        #expect(report.audio.duration == 12.5)
        #expect(report.audio.fileSizeBytes == Int64(audioData.count))
        #expect(report.interruptions.count == 1)
        #expect(report.samples.count >= 2)
        #expect(report.initialRoute == initialRoute)
        #expect(report.finalRoute == initialRoute)
        #expect(report.samples.allSatisfy { $0.audioRoute == initialRoute })
        #expect(report.events.map(\.name) == ["recordingStarted", "interruption: Teste de rota", "recordingStopped"])
        #expect(!report.environment.deviceModelIdentifier.isEmpty)
        #expect(report.metrics.interruptionCount == 1)
        #expect(report.metrics.totalBackgroundDuration == 0)
        #expect(report.metrics.longestBackgroundDuration == 0)
        #expect(!report.metrics.endedWhileInBackground)
        #expect(report.metrics.peakResidentMemoryBytes >= report.metrics.averageResidentMemoryBytes)
        #expect(report.scenario == .adHoc)
        #expect(report.assessment.outcome == .captured)
        #expect(!FileManager.default.fileExists(atPath: checkpointURL.path))
    }

    @Test @MainActor func captureBenchmarkMetricsSummarizeBatteryThermalAndBackgroundEvidence() {
        let route = CaptureBenchmarkRecorder.AudioRoute.unavailable
        let samples = [
            CaptureBenchmarkRecorder.Sample(
                capturedAt: Date(timeIntervalSince1970: 1_000),
                recordedDuration: 0,
                batteryLevel: 0.8,
                isOnExternalPower: false,
                thermalState: "nominal",
                freeStorage: 100,
                lowPowerModeEnabled: false,
                isOnWiFi: true,
                processResidentMemoryBytes: 100,
                processCPUPercent: 12,
                audioRoute: route
            ),
            CaptureBenchmarkRecorder.Sample(
                capturedAt: Date(timeIntervalSince1970: 4_600),
                recordedDuration: 3_600,
                batteryLevel: 0.65,
                isOnExternalPower: false,
                thermalState: "fair",
                freeStorage: 90,
                lowPowerModeEnabled: false,
                isOnWiFi: true,
                processResidentMemoryBytes: 180,
                processCPUPercent: 28,
                audioRoute: route
            )
        ]
        let events = [
            CaptureBenchmarkRecorder.Event(occurredAt: Date(timeIntervalSince1970: 1_100), name: "enteredBackground", route: route),
            CaptureBenchmarkRecorder.Event(occurredAt: Date(timeIntervalSince1970: 1_300), name: "returnedToForeground", route: route),
            CaptureBenchmarkRecorder.Event(occurredAt: Date(timeIntervalSince1970: 1_400), name: "enteredBackground", route: route),
            CaptureBenchmarkRecorder.Event(occurredAt: Date(timeIntervalSince1970: 1_450), name: "returnedToForeground", route: route),
            CaptureBenchmarkRecorder.Event(occurredAt: Date(timeIntervalSince1970: 1_460), name: "routeChanged: novo dispositivo disponível", route: route),
            CaptureBenchmarkRecorder.Event(occurredAt: Date(timeIntervalSince1970: 1_470), name: "interruption: Rota de entrada removida", route: route)
        ]

        let metrics = CaptureBenchmarkRecorder.metrics(for: samples, events: events, duration: 3_600)

        #expect(metrics.batteryStart == 0.8)
        #expect(metrics.batteryEnd == 0.65)
        #expect(abs((metrics.batteryDeltaPerHour ?? 0) - 0.15) < 0.0001)
        #expect(metrics.highestThermalState == "fair")
        #expect(metrics.averageProcessCPUPercent == 20)
        #expect(metrics.peakProcessCPUPercent == 28)
        #expect(metrics.averageResidentMemoryBytes == 140)
        #expect(metrics.peakResidentMemoryBytes == 180)
        #expect(metrics.enteredBackground)
        #expect(metrics.returnedToForeground)
        #expect(metrics.totalBackgroundDuration == 250)
        #expect(metrics.longestBackgroundDuration == 200)
        #expect(!metrics.endedWhileInBackground)
        #expect(metrics.interruptionCount == 1)
        #expect(metrics.routeChangeCount == 1)
    }

    @Test @MainActor func captureBenchmarkScenariosRequireTheEvidenceOfTheirPhysicalTest() {
        #expect(CaptureBenchmarkRecorder.Scenario.from(arguments: ["-captureBenchmarkScenario", "2m"]) == .twoMinutes)
        #expect(CaptureBenchmarkRecorder.Scenario.from(arguments: ["-captureBenchmarkScenario", "2h"]) == .twoHoursLocked)
        #expect(CaptureBenchmarkRecorder.Scenario.from(arguments: []) == .adHoc)

        let route = CaptureBenchmarkRecorder.AudioRoute.unavailable
        let samples = [
            CaptureBenchmarkRecorder.Sample(
                capturedAt: .now,
                recordedDuration: 0,
                batteryLevel: 0.8,
                thermalState: "nominal",
                freeStorage: 100,
                lowPowerModeEnabled: false,
                processResidentMemoryBytes: 100,
                processCPUPercent: 1,
                audioRoute: route
            ),
            CaptureBenchmarkRecorder.Sample(
                capturedAt: .now,
                recordedDuration: 120,
                batteryLevel: 0.79,
                thermalState: "nominal",
                freeStorage: 90,
                lowPowerModeEnabled: false,
                processResidentMemoryBytes: 120,
                processCPUPercent: 2,
                audioRoute: route
            )
        ]
        let metrics = CaptureBenchmarkRecorder.metrics(for: samples, events: [], duration: 120)
        let audio = CaptureBenchmarkRecorder.AudioSummary(fileName: "capture.m4a", duration: 120, fileSizeBytes: 1)

        #expect(CaptureBenchmarkRecorder.assessment(for: .twoMinutes, audio: audio, samples: samples, metrics: metrics).outcome == .passed)
        let lockedAssessment = CaptureBenchmarkRecorder.assessment(for: .twoHoursLocked, audio: audio, samples: samples, metrics: metrics)
        #expect(lockedAssessment.outcome == .incomplete)
        #expect(lockedAssessment.unmetCriteria.contains("O cenário exige entrada no segundo plano e retorno ou encerramento seguro."))

        let longSamples = [
            CaptureBenchmarkRecorder.Sample(
                capturedAt: Date(timeIntervalSince1970: 1_000),
                recordedDuration: 0,
                batteryLevel: 0.8,
                thermalState: "nominal",
                freeStorage: 100,
                lowPowerModeEnabled: false,
                processResidentMemoryBytes: 100,
                processCPUPercent: 1,
                audioRoute: route
            ),
            CaptureBenchmarkRecorder.Sample(
                capturedAt: Date(timeIntervalSince1970: 8_200),
                recordedDuration: 7_200,
                batteryLevel: 0.7,
                thermalState: "fair",
                freeStorage: 90,
                lowPowerModeEnabled: false,
                processResidentMemoryBytes: 120,
                processCPUPercent: 2,
                audioRoute: route
            )
        ]
        let lockedEvents = [
            CaptureBenchmarkRecorder.Event(occurredAt: Date(timeIntervalSince1970: 1_060), name: "enteredBackground", route: route),
            CaptureBenchmarkRecorder.Event(occurredAt: Date(timeIntervalSince1970: 8_140), name: "returnedToForeground", route: route)
        ]
        let longMetrics = CaptureBenchmarkRecorder.metrics(for: longSamples, events: lockedEvents, duration: 7_200)
        let longAudio = CaptureBenchmarkRecorder.AudioSummary(fileName: "capture.m4a", duration: 7_200, fileSizeBytes: 1)

        #expect(longMetrics.longestBackgroundDuration == 7_080)
        #expect(CaptureBenchmarkRecorder.assessment(for: .twoHoursLocked, audio: longAudio, samples: longSamples, metrics: longMetrics).outcome == .passed)

        let stoppedWhileLocked = CaptureBenchmarkRecorder.metrics(
            for: longSamples,
            events: [
                CaptureBenchmarkRecorder.Event(occurredAt: Date(timeIntervalSince1970: 1_060), name: "enteredBackground", route: route)
            ],
            duration: 7_200,
            observationEndedAt: Date(timeIntervalSince1970: 8_200)
        )
        #expect(stoppedWhileLocked.endedWhileInBackground)
        #expect(stoppedWhileLocked.longestBackgroundDuration == 7_140)
        #expect(CaptureBenchmarkRecorder.assessment(for: .twoHoursLocked, audio: longAudio, samples: longSamples, metrics: stoppedWhileLocked).outcome == .passed)
    }

    @Test @MainActor func transcriptSegmentsPreserveEvidenceTiming() {
        let segment = TranscriptSegmentDraft(startTime: 42.5, endTime: 47, text: "Decisão registrada", speakerID: nil, confidence: nil)
        #expect(segment.startTime == 42.5)
        #expect(segment.endTime == 47)
    }

    @Test @MainActor func timelineIsContinuousAcrossSegmentBoundaries() throws {
        let first = try AudioSegment(sequence: 1, fileName: "segment-00001.caf", firstSample: 0, lastSample: 999)
        let second = try AudioSegment(sequence: 2, fileName: "segment-00002.caf", firstSample: 1_000, lastSample: 1_749)
        let timeline = try AudioTimeline(sampleRate: 1_000, segments: [first, second])

        #expect(timeline.globalSampleCount == 1_750)
        #expect(timeline.duration == 1.75)
    }

    @Test @MainActor func timelineRejectsGapBetweenFinalizedSegments() throws {
        let first = try AudioSegment(sequence: 1, fileName: "segment-00001.caf", firstSample: 0, lastSample: 999)
        let gapped = try AudioSegment(sequence: 2, fileName: "segment-00002.caf", firstSample: 1_001, lastSample: 1_500)

        #expect(throws: TimelineGapError.self) {
            _ = try AudioTimeline(sampleRate: 1_000, segments: [first, gapped])
        }
    }

    @Test @MainActor func atomicManifestReplacementKeepsNewestTimeline() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("manifest.json")
        let first = try AudioSegment(sequence: 1, fileName: "segment-00001.caf", firstSample: 0, lastSample: 99)
        let second = try AudioSegment(sequence: 2, fileName: "segment-00002.caf", firstSample: 100, lastSample: 199)

        try AtomicManifestWriter.write(CaptureManifest(sessionID: UUID(), sampleRate: 100, finalizedSegments: [first]), to: destination)
        try AtomicManifestWriter.write(CaptureManifest(sessionID: UUID(), sampleRate: 100, finalizedSegments: [first, second]), to: destination)

        #expect(try AtomicManifestWriter.read(from: destination).finalizedSegments == [first, second])
        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("manifest.tmp").path))
    }

    @Test @MainActor func segmentWriterRollsOverBetweenBuffersWithoutTimelineGap() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let format = AVAudioFormat(standardFormatWithSampleRate: 1_000, channels: 1)!
        let writer = SegmentWriter(
            directory: directory,
            format: format,
            configuration: RecordingConfiguration(segmentDuration: .seconds(1)),
            sessionID: UUID()
        )

        for _ in 0..<3 {
            let mutableBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 600)!
            mutableBuffer.frameLength = 600
            _ = try writer.append(AVReadOnlyAudioPCMBuffer(copying: mutableBuffer))
        }

        let finalized = try writer.finish()
        let manifest = try writer.manifest()

        #expect(finalized.count == 3)
        #expect(manifest.finalizedSegments.map(\.firstSample) == [0, 600, 1_200])
        #expect(manifest.finalizedSegments.map(\.lastSample) == [599, 1_199, 1_799])
        #expect(manifest.finalizedSegments.allSatisfy {
            FileManager.default.fileExists(atPath: directory.appendingPathComponent($0.fileName).path)
        })
    }

    @Test @MainActor func recoveryScannerRebuildsTimelineWhenManifestIsMissing() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let format = AVAudioFormat(standardFormatWithSampleRate: 1_000, channels: 1)!
        let writer = SegmentWriter(
            directory: directory,
            format: format,
            configuration: RecordingConfiguration(segmentDuration: .seconds(1)),
            sessionID: UUID()
        )
        for _ in 0..<2 {
            let mutableBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 600)!
            mutableBuffer.frameLength = 600
            _ = try writer.append(AVReadOnlyAudioPCMBuffer(copying: mutableBuffer))
        }
        _ = try writer.finish()

        let result = try RecoveryScanner.scan(sessionDirectory: directory)

        #expect(result.manifestNeedsRepair)
        #expect(result.incompleteFiles.isEmpty)
        #expect(result.timeline.globalSampleCount == 1_200)
        #expect(result.validSegments.map(\.sequence) == [1, 2])
        #expect(result.validSegments.map(\.firstSample) == [0, 600])
    }

    @Test @MainActor func recoveryScannerPromotesReadableTemporarySegment() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let format = AVAudioFormat(standardFormatWithSampleRate: 1_000, channels: 1)!
        let writer = SegmentWriter(directory: directory, format: format, sessionID: UUID())
        let mutableBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 600)!
        mutableBuffer.frameLength = 600
        _ = try writer.append(AVReadOnlyAudioPCMBuffer(copying: mutableBuffer))
        _ = try writer.finish()

        let finalURL = RecordingFileManager.segmentURL(sequence: 1, in: directory)
        let temporaryURL = RecordingFileManager.segmentTemporaryURL(sequence: 1, in: directory)
        try FileManager.default.moveItem(at: finalURL, to: temporaryURL)

        let result = try RecoveryScanner.scan(sessionDirectory: directory)

        #expect(result.recoveredFiles == ["segment-00001.caf"])
        #expect(result.incompleteFiles.isEmpty)
        #expect(result.corruptFiles.isEmpty)
        #expect(FileManager.default.fileExists(atPath: finalURL.path))
        #expect(!FileManager.default.fileExists(atPath: temporaryURL.path))
    }

    @Test @MainActor func recoveryScannerKeepsUnreadableTemporaryAudioAsCorruptEvidence() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let format = AVAudioFormat(standardFormatWithSampleRate: 1_000, channels: 1)!
        let writer = SegmentWriter(directory: directory, format: format, sessionID: UUID())
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 600)!
        buffer.frameLength = 600
        _ = try writer.append(AVReadOnlyAudioPCMBuffer(copying: buffer))
        _ = try writer.finish()

        let corruptTemporaryURL = RecordingFileManager.segmentTemporaryURL(sequence: 2, in: directory)
        try Data("not a CAF".utf8).write(to: corruptTemporaryURL)

        let result = try RecoveryScanner.scan(sessionDirectory: directory)

        #expect(result.validSegments.map(\.sequence) == [1])
        #expect(result.corruptFiles == ["segment-00002.caf.tmp"])
        #expect(FileManager.default.fileExists(atPath: corruptTemporaryURL.path))
    }

    @Test @MainActor func interruptionCanSealAndResumeWithANewContinuousSegment() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let format = AVAudioFormat(standardFormatWithSampleRate: 1_000, channels: 1)!
        let writer = SegmentWriter(directory: directory, format: format, sessionID: UUID())
        let firstBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 600)!
        firstBuffer.frameLength = 600
        _ = try writer.append(AVReadOnlyAudioPCMBuffer(copying: firstBuffer))
        let sealed = try writer.finalizeActiveSegment()

        let resumedBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 400)!
        resumedBuffer.frameLength = 400
        _ = try writer.append(AVReadOnlyAudioPCMBuffer(copying: resumedBuffer))
        _ = try writer.finish()
        let manifest = try writer.manifest()

        #expect(sealed?.firstSample == 0)
        #expect(sealed?.lastSample == 599)
        #expect(manifest.finalizedSegments.map(\.firstSample) == [0, 600])
        #expect(manifest.finalizedSegments.map(\.lastSample) == [599, 999])
    }

    @Test @MainActor func manifestKeepsInterruptionContextAlongsideTheTimeline() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("manifest.json")
        let segment = try AudioSegment(sequence: 1, fileName: "segment-00001.caf", firstSample: 0, lastSample: 99)
        let interruption = AudioInterruption(
            occurredAt: Date(timeIntervalSince1970: 1_000),
            reason: "didBecomeInactive",
            previousSegmentSequence: 1,
            recoveryAttempted: true,
            recovered: true
        )

        let manifest = CaptureManifest(
            sessionID: UUID(),
            sampleRate: 100,
            finalizedSegments: [segment],
            interruptions: [interruption]
        )
        try AtomicManifestWriter.write(manifest, to: destination)

        #expect(try AtomicManifestWriter.read(from: destination).interruptions == [interruption])
    }

}
