import Foundation
import Testing
@testable import Prometheus

@MainActor
struct RecordingIntentControlTests {
    @Test func shortcutPhraseTranslationsAreIncludedInTheAppBundle() throws {
        let keys: Set<String> = [
            "Iniciar gravação no ${applicationName}",
            "Começar uma gravação no ${applicationName}",
            "Pausar gravação no ${applicationName}",
            "Retomar gravação no ${applicationName}"
        ]
        for language in ["pt-BR", "en"] {
            let url = try #require(Bundle.main.url(
                forResource: "AppShortcuts", withExtension: "strings", subdirectory: "\(language).lproj"
            ))
            let phrases = try #require(PropertyListSerialization.propertyList(
                from: Data(contentsOf: url), format: nil
            ) as? [String: String])
            #expect(Set(phrases.keys) == keys)
            #expect(phrases.values.allSatisfy { $0.contains("${applicationName}") })
            if language == "pt-BR" {
                #expect(phrases["Retomar gravação no ${applicationName}"] == "Retomar gravação no ${applicationName}")
            } else {
                #expect(phrases["Retomar gravação no ${applicationName}"] == "Resume recording in ${applicationName}")
            }
        }
    }

    @Test func pauseThenResumeUsesTheSameControlOwner() throws {
        let fixture = CaptureControlsFixture(state: .recording)
        let controls = fixture.controls
        try controls.perform(.pause)
        #expect(fixture.state == .paused)
        try controls.perform(.resume)
        #expect(fixture.state == .recording)
        #expect(fixture.pauseCount == 1 && fixture.resumeCount == 1)
    }

    @Test func repeatedCommandsDoNotInvokeTheRecorderAgain() throws {
        let fixture = CaptureControlsFixture(state: .recording)
        let controls = fixture.controls
        try controls.perform(.resume)
        try controls.perform(.pause)
        try controls.perform(.pause)
        try controls.perform(.resume)
        try controls.perform(.resume)
        #expect(fixture.pauseCount == 1 && fixture.resumeCount == 1)
    }

    @Test func resumeContinuesAnInterruptedSession() throws {
        let fixture = CaptureControlsFixture(state: .interrupted)
        try fixture.controls.perform(.resume)
        #expect(fixture.state == .recording)
        #expect(fixture.resumeCount == 1 && fixture.pauseCount == 0)
    }

    @Test func pauseDoesNotDisguiseAnInterruption() {
        let fixture = CaptureControlsFixture(state: .interrupted)
        #expect(throws: RecordingIntentControlError.interrupted) {
            try fixture.controls.perform(.pause)
        }
        #expect(fixture.state == .interrupted)
        #expect(fixture.pauseCount == 0 && fixture.resumeCount == 0)
    }

    @Test func idleSessionCannotBeResumedOrPaused() {
        let fixture = CaptureControlsFixture(state: .idle)
        for command in [RecordingIntentCommand.pause, .resume] {
            #expect(throws: RecordingIntentControlError.noActiveRecording) {
                try fixture.controls.perform(command)
            }
        }
        #expect(fixture.state == .idle)
        #expect(fixture.pauseCount == 0 && fixture.resumeCount == 0)
    }

    @Test func absentOwnerReportsUnavailable() {
        let fixture = CaptureControlsFixture(state: nil)
        #expect(throws: RecordingIntentControlError.unavailable) {
            try fixture.controls.perform(.resume)
        }
        #expect(fixture.resumeCount == 0)
    }

    @Test func commandsCannotRaceWithFinalization() {
        let fixture = CaptureControlsFixture(state: .recording)
        fixture.isFinalizing = true
        for command in [RecordingIntentCommand.pause, .resume] {
            #expect(throws: RecordingIntentControlError.finalizing) {
                try fixture.controls.perform(command)
            }
        }
        #expect(fixture.state == .recording)
        #expect(fixture.pauseCount == 0 && fixture.resumeCount == 0)
    }

    @Test func pendingPermissionAndCaptureFailureRequireAttention() {
        let fixture = CaptureControlsFixture(state: .requestingPermission)
        #expect(throws: RecordingIntentControlError.waitingForPermission) {
            try fixture.controls.perform(.resume)
        }
        fixture.state = .failed("Erro sintético")
        #expect(throws: RecordingIntentControlError.needsRecovery) {
            try fixture.controls.perform(.resume)
        }
        #expect(fixture.pauseCount == 0 && fixture.resumeCount == 0)
    }

    @Test func failedResumeIsNotReportedAsSuccess() {
        let fixture = CaptureControlsFixture(state: .paused)
        fixture.failResume = true
        #expect(throws: RecordingIntentControlError.couldNotResume) {
            try fixture.controls.perform(.resume)
        }
        #expect(fixture.resumeCount == 1)
        #expect(fixture.state == .failed("Falha de retomada"))
    }

    @Test func failedPauseIsNotReportedAsSuccess() {
        let fixture = CaptureControlsFixture(state: .recording)
        fixture.failPause = true
        #expect(throws: RecordingIntentControlError.couldNotPause) {
            try fixture.controls.perform(.pause)
        }
        #expect(fixture.pauseCount == 1)
        #expect(fixture.state == .recording)
    }
}

/// Sem microfone, arquivos, diário de captura ou alterações no singleton do app.
@MainActor
private final class CaptureControlsFixture {
    var state: RecordingEngine.EngineState?
    var isFinalizing = false
    var pauseCount = 0
    var resumeCount = 0
    var failPause = false
    var failResume = false

    init(state: RecordingEngine.EngineState?) { self.state = state }

    var controls: RecordingIntentControls {
        RecordingIntentControls(
            state: { [weak self] in self?.state },
            isFinalizing: { [weak self] in self?.isFinalizing ?? false },
            pause: { [weak self] in
                guard let self else { return }
                pauseCount += 1
                if !failPause { state = .paused }
            },
            resume: { [weak self] in
                guard let self else { return }
                resumeCount += 1
                state = failResume ? .failed("Falha de retomada") : .recording
            }
        )
    }
}
