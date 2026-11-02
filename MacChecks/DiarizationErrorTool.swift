import Foundation

@main struct DiarizationErrorTool {
    static func main() {
        do {
            guard CommandLine.arguments.count == 2 else { throw DiarizationErrorEvaluation.Failure.invalidInput }
            let url = URL(fileURLWithPath: CommandLine.arguments[1])
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values.isRegularFile == true, let bytes = values.fileSize, bytes <= 16 * 1_024 * 1_024 else {
                throw DiarizationErrorEvaluation.Failure.invalidInput
            }
            let data = try Data(contentsOf: url)
            guard data.count <= 16 * 1_024 * 1_024 else { throw DiarizationErrorEvaluation.Failure.invalidInput }
            let input = try JSONDecoder().decode(DiarizationErrorInput.self, from: data)
            let report = try DiarizationErrorEvaluation.evaluate(input)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
            try FileHandle.standardOutput.write(contentsOf: encoder.encode(report) + Data([10]))
        } catch {
            // No labels, paths, transcript content or private decoder errors.
            try? FileHandle.standardError.write(contentsOf: Data("Não foi possível avaliar. Use: MacChecks/evaluate-diarization.sh referencia.json (JSON válido, até 16 MB, 128 vozes, 100 mil intervalos por fonte).\n".utf8))
            exit(1)
        }
    }
}
