import Foundation

@main struct DiarizationErrorTool {
    static func main() {
        do {
            let args = Array(CommandLine.arguments.dropFirst())
            if args.count == 2 && args[0] == "--prepare-reference" {
                let draft = try DiarizationCheckpointEvaluation.template(checkpoint: read(args[1], maximum: 64 * 1_024 * 1_024))
                try FileHandle.standardOutput.write(contentsOf: draft + Data([10]))
                return
            }
            guard args.count == 1 || (args.count == 3 && args[1] == "--checkpoint") else {
                throw DiarizationErrorEvaluation.Failure.invalidInput
            }
            let data = try read(args[0], maximum: 16 * 1_024 * 1_024)
            let input: DiarizationErrorInput
            if args.count == 3 {
                input = try DiarizationCheckpointEvaluation.input(reference: data,
                    checkpoint: read(args[2], maximum: 64 * 1_024 * 1_024))
            } else { input = try JSONDecoder().decode(DiarizationErrorInput.self, from: data) }
            let report = try DiarizationErrorEvaluation.evaluate(input)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
            try FileHandle.standardOutput.write(contentsOf: encoder.encode(report) + Data([10]))
        } catch {
            try? FileHandle.standardError.write(contentsOf: Data("Não foi possível avaliar. Use: MacChecks/evaluate-diarization.sh referencia.json [--checkpoint checkpoint.json]. A referência e o checkpoint devem ser completos e corresponder à mesma reunião.\n".utf8))
            exit(1)
        }
    }
    private static func read(_ path: String, maximum: Int) throws -> Data {
            let url = URL(fileURLWithPath: path)
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values.isRegularFile == true, let bytes = values.fileSize, bytes <= maximum else {
                throw DiarizationErrorEvaluation.Failure.invalidInput
            }
            let data = try Data(contentsOf: url)
            guard data.count <= maximum else { throw DiarizationErrorEvaluation.Failure.invalidInput }
            return data
    }
}
