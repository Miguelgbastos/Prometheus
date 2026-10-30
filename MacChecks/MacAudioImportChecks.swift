import CryptoKit
import Foundation

/// Arquivos sintéticos exclusivos deste processo; sem iCloud nem biblioteca real.
@main
struct MacAudioImportChecks {
    static func main() async throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent("prometheus-audio-checks-\(UUID())")
        try manager.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: root) }
        let content = Data(repeating: 42, count: 2_097_169) // mais de dois blocos de hash
        let source = root.appendingPathComponent("source")
        try content.write(to: source)
        let artifact = item("audio.m4a", content)
        let store = MacAudioArtifactStore(directory: root.appendingPathComponent("download"))
        try MacAudioArtifactStore.validate(descriptor([artifact]))
        let installed = try store.install(from: source, artifact: artifact)
        try check(store.matches(artifact))
        try check(Data(contentsOf: installed) == content)
        // Idempotência: uma cópia válida não precisa mais da fonte temporária.
        let reused = try store.install(from: root.appendingPathComponent("missing"), artifact: artifact)
        precondition(reused == installed)

        let wrong = Data(repeating: 43, count: content.count)
        try wrong.write(to: installed)
        try check(!store.matches(artifact)) // mesmo tamanho não basta
        let badSource = root.appendingPathComponent("bad")
        try wrong.write(to: badSource)
        try expect(.integrityMismatch) { try store.install(from: badSource, artifact: artifact) }
        try check(Data(contentsOf: installed) == wrong)
        // Reparação promove só o arquivo validado e conserva a versão anterior.
        try store.install(from: source, artifact: artifact)
        try check(Data(contentsOf: installed) == content)
        let backups = try manager.contentsOfDirectory(at: store.directory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix(".previous-") }
        try check(backups.count == 1 && Data(contentsOf: backups[0]) == wrong)

        try wrong.write(to: installed)
        let failedCommit = MacAudioArtifactStore(directory: store.directory, committer: { _, _, _ in
            throw CocoaError(.fileWriteOutOfSpace)
        })
        try expect(.fileOperationFailed) { try failedCommit.install(from: source, artifact: artifact) }
        try check(Data(contentsOf: installed) == wrong)
        try check(manager.contentsOfDirectory(atPath: store.directory.path)
            .allSatisfy { !$0.hasPrefix(".download-") })

        try expect(.fileOperationFailed) {
            try store.install(from: root.appendingPathComponent("missing"), artifact: artifact)
        }
        try check(Data(contentsOf: installed) == wrong)
        let truncated = root.appendingPathComponent("truncated")
        try Data([42]).write(to: truncated)
        try expect(.integrityMismatch) { try store.install(from: truncated, artifact: artifact) }
        try check(Data(contentsOf: installed) == wrong)

        let legacy = CloudAudioArtifact(remoteName: "legacy.m4a", checksum: nil, byteCount: Int64(content.count))
        try store.install(from: source, artifact: legacy)
        try check(store.matches(legacy))
        let upper = CloudAudioArtifact(remoteName: "upper.m4a", checksum: artifact.checksum?.uppercased(), byteCount: artifact.byteCount)
        try store.install(from: source, artifact: upper)
        try check(store.matches(upper))

        // Retoma por artefato: a falha do segundo não invalida o primeiro.
        let segmented = MacAudioArtifactStore(directory: root.appendingPathComponent("segmented"))
        let manifest = item("manifest.json", content)
        let segment = item("segments/0001.caf", content)
        try MacAudioArtifactStore.validate(descriptor([manifest, segment]))
        try segmented.install(from: source, artifact: manifest)
        try expect(.integrityMismatch) { try segmented.install(from: truncated, artifact: segment) }
        try check(segmented.matches(manifest))
        try check(!segmented.matches(segment))
        try segmented.install(from: root.appendingPathComponent("missing"), artifact: manifest)
        try segmented.install(from: source, artifact: segment)
        try check(segmented.matches(manifest) && segmented.matches(segment))

        for path in ["../escape", "/absolute", "a//b", "a/", ".", "a/../b", "a\\b", "a\0b"] {
            try expect(.unsafePath) { try MacAudioArtifactStore.validate(descriptor([item(path, content)])) }
        }
        for checksum in ["", "z" + String(repeating: "0", count: 63), String(repeating: "0", count: 63)] {
            try expect(.invalidDescriptor) { try MacAudioArtifactStore.validate(descriptor([
                .init(remoteName: "x", checksum: checksum, byteCount: 1)
            ])) }
        }
        try expect(.invalidDescriptor) { try MacAudioArtifactStore.validate(descriptor([artifact, artifact])) }
        try expect(.invalidDescriptor) { try MacAudioArtifactStore.validate(descriptor([item("A", content), item("a", content)])) }
        try expect(.invalidDescriptor) { try MacAudioArtifactStore.validate(descriptor([item("a", content), item("a/b", content)])) }
        try expect(.invalidDescriptor) { try MacAudioArtifactStore.validate(descriptor([])) }
        try expect(.invalidDescriptor) { try MacAudioArtifactStore.validate(.init(
            format: "m4a", totalBytes: 1, duration: 1, checksum: nil, artifacts: [artifact])) }
        try expect(.invalidDescriptor) { try MacAudioArtifactStore.validate(.init(
            format: "m4a", totalBytes: .max, duration: 1, checksum: nil, artifacts: [
                .init(remoteName: "a", checksum: nil, byteCount: .max), .init(remoteName: "b", checksum: nil, byteCount: 1)
            ])) }

        let outside = root.appendingPathComponent("outside")
        try manager.createDirectory(at: outside, withIntermediateDirectories: false)
        let link = store.directory.appendingPathComponent("segments")
        try manager.createSymbolicLink(at: link, withDestinationURL: outside)
        try expect(.unsafePath) { try store.install(from: source, artifact: item("segments/chunk.caf", content)) }
        try check(manager.contentsOfDirectory(atPath: outside.path).isEmpty)
        let linkedFile = store.directory.appendingPathComponent("linked.m4a")
        try manager.createSymbolicLink(at: linkedFile, withDestinationURL: source)
        let linkedArtifact = item("linked.m4a", content)
        try check(!store.matches(linkedArtifact))
        try expect(.unsafePath) { try store.install(from: source, artifact: linkedArtifact) }
        try check(Data(contentsOf: source) == content)

        let cancellation = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try store.install(from: source, artifact: item("cancelled.m4a", content))
        }
        do { _ = try await cancellation.value; preconditionFailure("Cancelamento ignorado") }
        catch is CancellationError { }
        precondition(!manager.fileExists(atPath: store.directory.appendingPathComponent("cancelled.m4a").path))
        print("MacAudioImportChecks: integridade, leitura em blocos, legado, retomada, falhas, caminhos e cancelamento OK")
    }

    static func item(_ name: String, _ content: Data) -> CloudAudioArtifact {
        .init(remoteName: name, checksum: SHA256.hash(data: content).map { String(format: "%02x", $0) }.joined(), byteCount: Int64(content.count))
    }

    static func check(_ condition: Bool) { precondition(condition) }

    static func descriptor(_ items: [CloudAudioArtifact]) -> CloudAudioDescriptor {
        .init(format: "m4a", totalBytes: items.reduce(0) { $0 + $1.byteCount }, duration: 1, checksum: nil, artifacts: items)
    }

    @discardableResult static func expect<T>(_ expected: MacAudioImportError, _ operation: () throws -> T) throws -> Bool {
        do { _ = try operation(); preconditionFailure("Erro esperado: \(expected)") }
        catch let error as MacAudioImportError { precondition(error == expected) }
        return true
    }
}
