import AVFAudio
import Foundation

struct RecoveryScanResult: Sendable, Equatable {
    let timeline: AudioTimeline
    let validSegments: [AudioSegment]
    let interruptions: [AudioInterruption]
    let recoveredFiles: [String]
    let incompleteFiles: [String]
    /// Arquivos que permaneceram no diretório, mas não podem ser usados para
    /// reconstituir a linha do tempo. Nunca são apagados automaticamente:
    /// preservamos a evidência para diagnóstico ou recuperação futura.
    let corruptFiles: [String]
    let manifestNeedsRepair: Bool
}

enum RecoveryScanError: LocalizedError {
    case noValidSegments
    case incompatibleSampleRate(file: String)

    var errorDescription: String? {
        switch self {
        case .noValidSegments: "Nenhum segmento de áudio válido foi encontrado."
        case .incompatibleSampleRate(let file): "O segmento \(file) usa uma taxa de amostragem incompatível."
        }
    }
}

/// Reconstrói a fonte de verdade a partir dos arquivos existentes. Manifest e
/// SwiftData não são usados para inventar segmentos ausentes.
enum RecoveryScanner {
    static func scan(sessionDirectory: URL) throws -> RecoveryScanResult {
        let files = try FileManager.default.contentsOfDirectory(
            at: sessionDirectory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        )
        let candidates = files.compactMap { Candidate(url: $0) }
        let finalizedSequences = Set(candidates.filter { !$0.isTemporary }.map(\.sequence))
        var recoveredFiles: [String] = []
        var incompleteFiles = files.filter { $0.pathExtension == "tmp" }.map(\.lastPathComponent).sorted()
        var corruptFiles: [String] = []

        // Um CAF temporário pode sobreviver a um crash. Se o header e os
        // frames puderem ser lidos, promovemos o arquivo para a forma final;
        // se já existe um final com a mesma sequência, o temporário é apenas
        // evidência incompleta e não pode sobrescrever o original.
        for temporary in candidates where temporary.isTemporary {
            guard !finalizedSequences.contains(temporary.sequence) else { continue }
            guard let file = try? AVAudioFile(forReading: temporary.url), file.length > 0 else {
                corruptFiles.append(temporary.url.lastPathComponent)
                continue
            }
            let finalURL = RecordingFileManager.segmentURL(sequence: temporary.sequence, in: sessionDirectory)
            try AtomicSegmentFinalizer.finalize(temporaryURL: temporary.url, destinationURL: finalURL)
            recoveredFiles.append(finalURL.lastPathComponent)
            incompleteFiles.removeAll { $0 == temporary.url.lastPathComponent }
        }

        let currentFiles = try FileManager.default.contentsOfDirectory(
            at: sessionDirectory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        )
        let segmentURLs = currentFiles.compactMap { url -> (sequence: Int, url: URL, state: AudioSegmentState)? in
            guard let sequence = sequence(from: url.lastPathComponent) else { return nil }
            return (sequence, url, recoveredFiles.contains(url.lastPathComponent) ? .recovered : .finalized)
        }
        .sorted { $0.sequence < $1.sequence }

        var segments: [AudioSegment] = []
        var firstSample: Int64 = 0
        var sampleRate: Double?
        for candidate in segmentURLs {
            do {
                let file = try AVAudioFile(forReading: candidate.url)
                guard file.length > 0 else {
                    incompleteFiles.append(candidate.url.lastPathComponent)
                    corruptFiles.append(candidate.url.lastPathComponent)
                    continue
                }
                let fileSampleRate = file.processingFormat.sampleRate
                if let sampleRate, abs(sampleRate - fileSampleRate) > 0.001 {
                    throw RecoveryScanError.incompatibleSampleRate(file: candidate.url.lastPathComponent)
                }
                sampleRate = fileSampleRate
                let segment = try AudioSegment(
                    sequence: candidate.sequence,
                    fileName: candidate.url.lastPathComponent,
                    firstSample: firstSample,
                    lastSample: firstSample + file.length - 1,
                    state: candidate.state,
                    fileSize: Int64((try? candidate.url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                )
                segments.append(segment)
                firstSample += file.length
            } catch let error as RecoveryScanError {
                throw error
            } catch {
                incompleteFiles.append(candidate.url.lastPathComponent)
                corruptFiles.append(candidate.url.lastPathComponent)
            }
        }

        guard let sampleRate, !segments.isEmpty else { throw RecoveryScanError.noValidSegments }
        let manifestURL = sessionDirectory.appendingPathComponent("manifest.json")
        let storedManifest = try? AtomicManifestWriter.read(from: manifestURL)
        let interruptions = storedManifest?.interruptions ?? []
        let timeline = try AudioTimeline(sampleRate: sampleRate, segments: segments, interruptions: interruptions)
        let manifestNeedsRepair: Bool
        if let manifest = storedManifest {
            manifestNeedsRepair = manifest.sampleRate != timeline.sampleRate || manifest.finalizedSegments != segments
        } else {
            manifestNeedsRepair = true
        }
        return RecoveryScanResult(
            timeline: timeline,
            validSegments: segments,
            interruptions: interruptions,
            recoveredFiles: recoveredFiles.sorted(),
            incompleteFiles: incompleteFiles.sorted(),
            corruptFiles: Array(Set(corruptFiles)).sorted(),
            manifestNeedsRepair: manifestNeedsRepair
        )
    }

    private static func sequence(from fileName: String) -> Int? {
        guard fileName.hasPrefix("segment-"), fileName.hasSuffix(".caf") else { return nil }
        return Int(fileName.dropFirst("segment-".count).dropLast(".caf".count))
    }

    private struct Candidate {
        let sequence: Int
        let url: URL
        let isTemporary: Bool

        init?(url: URL) {
            let name = url.lastPathComponent
            if let sequence = Self.sequence(from: name) {
                self.sequence = sequence
                self.url = url
                self.isTemporary = false
                return
            }
            guard name.hasPrefix("segment-"), name.hasSuffix(".caf.tmp") else { return nil }
            let value = name.dropFirst("segment-".count).dropLast(".caf.tmp".count)
            guard let sequence = Int(value) else { return nil }
            self.sequence = sequence
            self.url = url
            self.isTemporary = true
        }

        private static func sequence(from fileName: String) -> Int? {
            guard fileName.hasPrefix("segment-"), fileName.hasSuffix(".caf") else { return nil }
            return Int(fileName.dropFirst("segment-".count).dropLast(".caf".count))
        }
    }
}
