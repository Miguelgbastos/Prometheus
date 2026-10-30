import Foundation
import Testing
@testable import Prometheus

struct SpeakerLinkingQualityTests {
    @Test func similarVoicesCompetingForOneProfileRemainSeparate() {
        let previous = UUID()
        let voices: [String: [Float]] = ["a": [1, 0], "b": [0.99, 0.01]]
        #expect(FluidAudioDiarizationProvider.linkProfiles(voices, cleanDurations: ["a": 100, "b": 2],
            previousProfiles: [previous.uuidString: [1, 0]]).isEmpty)
    }

    @Test func clearReciprocalMatchesPreserveTwoDistinctIdentities() {
        let first = UUID(), second = UUID()
        let voices: [String: [Float]] = ["a": [0.99, 0.01], "b": [0.01, 0.99]]
        let linked = FluidAudioDiarizationProvider.linkProfiles(voices, cleanDurations: ["a": 5, "b": 8],
            previousProfiles: [first.uuidString: [1, 0], second.uuidString: [0, 1]])
        #expect(linked == ["a": first, "b": second])
    }

    @Test func aClearWinnerDoesNotGiveTheOtherVoiceItsSecondChoice() {
        let previous = UUID()
        let linked = FluidAudioDiarizationProvider.linkProfiles(["a": [1, 0], "b": [0.8, 0.6]],
            cleanDurations: ["a": 5, "b": 5], previousProfiles: [previous.uuidString: [1, 0]])
        #expect(linked == ["a": previous])
    }

    @Test func aVoiceAmbiguousBetweenOldProfilesStillCountsAsACompetitor() {
        let first = UUID(), second = UUID()
        let linked = FluidAudioDiarizationProvider.linkProfiles(
            ["a": [1, 0], "b": [0.98480775, 0.17364818]], cleanDurations: ["a": 5, "b": 5],
            previousProfiles: [first.uuidString: [1, 0], second.uuidString: [0.9396926, 0.3420201]])
        #expect(linked.isEmpty, "Não descartar a rival só por ela ser ambígua no sentido direto")
    }

    @Test func tooLittleCleanSpeechCannotStealAnEstablishedIdentity() {
        let previous = UUID()
        let linked = FluidAudioDiarizationProvider.linkProfiles(["a": [1, 0], "b": [1, 0]],
            cleanDurations: ["a": 5, "b": 0.3], previousProfiles: [previous.uuidString: [1, 0]])
        #expect(linked == ["a": previous])
    }

    @Test func completedOldCheckpointsRemainReadableButDoNotResumeWithMixedRules() throws {
        let checkpoint = DiarizationCheckpoint(audioDuration: 600, expectedSpeakerCount: nil)
        for version in [4, 5] {
            var data = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(checkpoint)) as? [String: Any])
            data["version"] = version
            let old = try JSONDecoder().decode(DiarizationCheckpoint.self, from: JSONSerialization.data(withJSONObject: data))
            #expect(old.isReadable(audioDuration: 600, expectedSpeakerCount: nil))
            #expect(!old.isCompatible(audioDuration: 600, expectedSpeakerCount: nil))
        }
    }
}
