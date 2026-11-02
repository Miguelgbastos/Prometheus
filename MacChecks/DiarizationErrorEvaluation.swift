import Foundation

/// Offline evaluation only; never linked into either app or used to tune an
/// individual meeting's speaker count. Labels are opaque and never exported.
nonisolated struct DiarizationErrorInput: Codable {
    let durationSeconds: Double
    let reference: [AcousticReferenceInterval]
    let predicted: [AcousticReferenceInterval]
}

nonisolated struct DiarizationErrorReport: Encodable {
    let schemaVersion = 1
    let metric = "DER; optimal one-to-one mapping; full recording; overlap included; collar 0s"
    let durationSeconds: Double
    let referenceSpeakerCount: Int
    let predictedSpeakerCount: Int
    var referenceSpeakerSeconds = 0.0
    var missedSpeakerSeconds = 0.0
    var falseAlarmSpeakerSeconds = 0.0
    var confusionSpeakerSeconds = 0.0
    var correctSpeakerSeconds = 0.0
    var referenceOverlapSeconds = 0.0
    var predictedOverlapSeconds = 0.0
    var overlapIntersectionSeconds = 0.0
    // nil means no reference speech, never a passing score for silence.
    var diarizationErrorRate: Double?
    var overlapPrecision: Double?
    var overlapRecall: Double?
}

nonisolated enum DiarizationErrorEvaluation {
    enum Failure: Error { case invalidInput }
    private struct Change { let speaker: String; let delta: Int; let reference: Bool }
    private struct Region { let seconds: Double; let reference: [Int]; let predicted: [Int] }

    static func evaluate(_ input: DiarizationErrorInput) throws -> DiarizationErrorReport {
        let intervals = input.reference + input.predicted
        let refIDs = Set(input.reference.map(\.speakerID)).sorted()
        let hypIDs = Set(input.predicted.map(\.speakerID)).sorted()
        guard input.durationSeconds.isFinite, input.durationSeconds > 0, input.durationSeconds <= 604_800,
              input.reference.count <= 100_000, input.predicted.count <= 100_000,
              refIDs.count <= 128, hypIDs.count <= 128,
              intervals.allSatisfy({
                  !$0.speakerID.isEmpty && $0.speakerID.count <= 128 && $0.start.isFinite && $0.end.isFinite
                      && $0.start >= 0 && $0.end > $0.start && $0.end <= input.durationSeconds
              }) else { throw Failure.invalidInput }
        let refIndex = Dictionary(uniqueKeysWithValues: refIDs.enumerated().map { ($0.element, $0.offset) })
        let hypIndex = Dictionary(uniqueKeysWithValues: hypIDs.enumerated().map { ($0.element, $0.offset) })
        var events: [Double: [Change]] = [0: [], input.durationSeconds: []]
        for (turns, reference) in [(input.reference, true), (input.predicted, false)] {
            for turn in turns {
                events[turn.start, default: []].append(.init(speaker: turn.speakerID, delta: 1, reference: reference))
                events[turn.end, default: []].append(.init(speaker: turn.speakerID, delta: -1, reference: reference))
            }
        }
        let times = events.keys.sorted()
        var refs: [String: Int] = [:], hyps: [String: Int] = [:]
        var regions: [Region] = []
        let size = max(refIDs.count, hypIDs.count)
        var weights = Array(repeating: Array(repeating: 0.0, count: size), count: size)
        for index in times.indices.dropLast() {
            for event in events[times[index]] ?? [] {
                if event.reference {
                    refs[event.speaker, default: 0] += event.delta
                    if refs[event.speaker] == 0 { refs.removeValue(forKey: event.speaker) }
                } else {
                    hyps[event.speaker, default: 0] += event.delta
                    if hyps[event.speaker] == 0 { hyps.removeValue(forKey: event.speaker) }
                }
            }
            let seconds = times[index + 1] - times[index]
            // Set semantics: duplicate/overlapping turns of the SAME speaker
            // are one active voice, not artificial overlap or extra duration.
            let actual = refs.keys.compactMap { refIndex[$0] }.sorted()
            let observed = hyps.keys.compactMap { hypIndex[$0] }.sorted()
            regions.append(.init(seconds: seconds, reference: actual, predicted: observed))
            for r in actual { for h in observed { weights[r][h] += seconds } }
        }
        let mapping = maximumAssignment(weights)
        var report = DiarizationErrorReport(durationSeconds: input.durationSeconds,
            referenceSpeakerCount: refIDs.count, predictedSpeakerCount: hypIDs.count)
        for region in regions {
            let r = region.reference.count, h = region.predicted.count
            let correct = region.reference.filter { region.predicted.contains(mapping[$0]) }.count
            report.referenceSpeakerSeconds += region.seconds * Double(r)
            report.missedSpeakerSeconds += region.seconds * Double(max(0, r - h))
            report.falseAlarmSpeakerSeconds += region.seconds * Double(max(0, h - r))
            report.confusionSpeakerSeconds += region.seconds * Double(min(r, h) - correct)
            report.correctSpeakerSeconds += region.seconds * Double(correct)
            if r > 1 { report.referenceOverlapSeconds += region.seconds }
            if h > 1 { report.predictedOverlapSeconds += region.seconds }
            if r > 1 && h > 1 { report.overlapIntersectionSeconds += region.seconds }
        }
        if report.referenceSpeakerSeconds > 0 {
            report.diarizationErrorRate = (report.missedSpeakerSeconds + report.falseAlarmSpeakerSeconds
                + report.confusionSpeakerSeconds) / report.referenceSpeakerSeconds
        }
        if report.predictedOverlapSeconds > 0 {
            report.overlapPrecision = report.overlapIntersectionSeconds / report.predictedOverlapSeconds
        }
        if report.referenceOverlapSeconds > 0 {
            report.overlapRecall = report.overlapIntersectionSeconds / report.referenceOverlapSeconds
        }
        return report
    }

    /// Hungarian assignment, O(n³), padded with zero-weight dummy speakers.
    /// A global bijection prevents a merged or split cluster from being
    /// relabelled independently for each turn to hide attribution mistakes.
    static func maximumAssignment(_ weights: [[Double]]) -> [Int] {
        let n = weights.count
        guard n > 0 else { return [] }
        precondition(weights.allSatisfy { $0.count == n && $0.allSatisfy { $0.isFinite } })
        var u = Array(repeating: 0.0, count: n + 1), v = u
        var p = Array(repeating: 0, count: n + 1), way = p
        for i in 1...n {
            p[0] = i
            var j0 = 0
            var minimum = Array(repeating: Double.infinity, count: n + 1)
            var used = Array(repeating: false, count: n + 1)
            repeat {
                used[j0] = true
                let i0 = p[j0]
                var delta = Double.infinity, j1 = 0
                for j in 1...n where !used[j] {
                    let cost = -weights[i0 - 1][j - 1] - u[i0] - v[j]
                    if cost < minimum[j] { minimum[j] = cost; way[j] = j0 }
                    if minimum[j] < delta { delta = minimum[j]; j1 = j }
                }
                for j in 0...n {
                    if used[j] { u[p[j]] += delta; v[j] -= delta }
                    else { minimum[j] -= delta }
                }
                j0 = j1
            } while p[j0] != 0
            repeat {
                let j1 = way[j0]
                p[j0] = p[j1]
                j0 = j1
            } while j0 != 0
        }
        var result = Array(repeating: 0, count: n)
        for j in 1...n { result[p[j] - 1] = j - 1 }
        return result
    }
}
