import Foundation
import CoreMedia
import Speech

nonisolated struct SpeechTimedTextSpan: Sendable, Equatable {
    let startTime: Double
    let endTime: Double
    let text: String
    let confidence: Double?
}

/// Preserva os intervalos que o Speech associa ao texto. `Result.range` é o
/// intervalo de uma frase/passagem, não necessariamente o de uma palavra.
/// Se houver conteúdo lexical sem intervalo válido, preserva a passagem INTEIRA
/// com o intervalo amplo. Misturar palavras temporizadas e fallbackStart para
/// uma palavra no meio mudaria sua ordem ao ordenar os segmentos por tempo.
nonisolated enum SpeechTimedTextSegmentation {
    static func segments(from text: AttributedString, fallbackRange: CMTimeRange) -> [SpeechTimedTextSpan] {
        let fallbackStart = fallbackRange.start.seconds
        let fallbackEnd = CMTimeRangeGetEnd(fallbackRange).seconds
        guard fallbackStart.isFinite, fallbackEnd.isFinite,
              fallbackStart >= 0, fallbackEnd > fallbackStart else { return [] }
        var pieces: [(text: String, start: Double, end: Double, confidence: Double?)] = []
        var prefix = ""
        var previousLexicalStart = fallbackStart
        for run in text.runs {
            let fragment = String(text[run.range].characters)
            guard !fragment.isEmpty else { continue }
            let time = run.audioTimeRange
            let start = time?.start.seconds ?? .nan
            let end = time.map { CMTimeRangeGetEnd($0).seconds } ?? .nan
            let resolvedStart = max(fallbackStart, start)
            let resolvedEnd = min(fallbackEnd, end)
            let hasTime = start.isFinite && end.isFinite && start >= fallbackStart - 0.01
                && end <= fallbackEnd + 0.01 && end > start && resolvedEnd > resolvedStart
            let onlyPunctuationOrWhitespace = fragment.unicodeScalars.allSatisfy({
                CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.punctuationCharacters.contains($0)
            })
            if !onlyPunctuationOrWhitespace {
                guard hasTime, resolvedStart >= previousLexicalStart else {
                    let value = String(text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                    return value.isEmpty ? [] : [.init(startTime: fallbackStart, endTime: fallbackEnd, text: value, confidence: nil)]
                }
                previousLexicalStart = resolvedStart
            }
            if onlyPunctuationOrWhitespace {
                if let last = pieces.last {
                    pieces[pieces.count - 1] = (last.text + fragment, last.start, last.end, last.confidence)
                } else { prefix += fragment }
                continue
            }
            let confidence = run.transcriptionConfidence.flatMap { $0.isFinite && (0...1).contains($0) ? $0 : nil }
            let joinedFragment = prefix + fragment
            prefix = ""
            if let last = pieces.last, last.start == resolvedStart, last.end == resolvedEnd {
                pieces[pieces.count - 1] = (last.text + joinedFragment, last.start, last.end,
                    [last.confidence, confidence].compactMap { $0 }.min())
            } else {
                pieces.append((joinedFragment, resolvedStart, resolvedEnd, confidence))
            }
        }
        if !prefix.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            pieces.append((prefix, fallbackStart, fallbackEnd, nil))
        }
        // Whitespace-only runs are not speech. Punctuation remains associated
        // with its neighbouring text; it does not invent an acoustic word.
        return pieces.compactMap { piece in
            let value = piece.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { return nil }
            return .init(startTime: piece.start, endTime: piece.end, text: value, confidence: piece.confidence)
        }
    }
}
