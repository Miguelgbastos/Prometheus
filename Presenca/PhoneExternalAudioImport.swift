import SwiftData
import SwiftUI

@MainActor enum PhoneExternalAudioImport {
    static func commit(_ prepared: PreparedExternalAudio, title: String, date: Date, context: ModelContext,
                       captureIsActive: () -> Bool, root: URL? = nil) async throws -> Recording {
        guard !captureIsActive() else { throw ExternalAudioImportError.captureActive }
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, title.count <= 512,
              date.timeIntervalSince1970.isFinite else { throw ExternalAudioImportError.invalid }
        func existing() throws -> Recording? {
            try context.fetch(FetchDescriptor<Recording>()).first { recording in
                if recording.captureSessionID == prepared.id || recording.audioAsset?.checksum == prepared.manifest.audioHash { return true }
                let directory = recording.originalAudioURL.deletingLastPathComponent()
                return (try? ExternalAudioImport.manifest(in: directory).sourceHash) == prepared.manifest.sourceHash
            }
        }
        if let existing = try existing() { return existing }
        let parent = try root ?? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: true).appendingPathComponent("ImportedAudio", isDirectory: true)
        let directory = try await ExternalAudioImport.publish(prepared, beneath: parent)
        var committed = false
        defer { if !committed { try? ExternalAudioImport.discardUncommitted(prepared, beneath: parent) } }
        try Task.checkCancellation()
        guard !captureIsActive() else { throw ExternalAudioImportError.captureActive }
        if let existing = try existing() {
            committed = existing.captureSessionID == prepared.id
            return existing
        }
        let recording = Recording(title: title, createdAt: date, duration: prepared.manifest.duration,
            originalAudioPath: RecordingFileManager.persistentPath(for: directory.appendingPathComponent("audio.m4a")), captureSessionID: prepared.id)
        let asset = AudioAsset(relativeFilePath: recording.originalAudioPath, format: "m4a", fileSize: prepared.manifest.audioBytes,
            duration: prepared.manifest.duration, checksum: prepared.manifest.audioHash)
        recording.audioAsset = asset; asset.recording = recording
        context.insert(recording); context.insert(asset)
        do { try context.save() }
        catch { context.rollback(); throw error }
        committed = true
        return recording
    }
}

struct PhoneExternalAudioImportView: View {
    @Environment(\.modelContext) private var context
    @Environment(RecordingEngine.self) private var engine
    @Environment(ProcessingCoordinator.self) private var processing
    @Environment(CloudRecordingSyncCoordinator.self) private var cloud
    @State private var resources = ResourceMonitor()
    @AppStorage("processingProfile") private var profileRaw = ProcessingProfile.balanced.rawValue
    @AppStorage("processingPreference") private var preferenceRaw = ProcessingPreference.iPhoneFirst.rawValue
    @AppStorage("processingSchedule") private var scheduleRaw = ProcessingSchedule.automatic.rawValue
    @AppStorage("deferBelowTwentyPercent") private var deferBelowTwentyPercent = true
    @AppStorage("transcriptionLocale") private var locale = "pt-BR"
    @AppStorage("cloudSyncEnabled") private var sync = true
    var onImported: (UUID) -> Void = { _ in }
    private var capturing: Bool { engine.isCapturing || engine.isFinalizing || engine.state == .requestingPermission }
    var body: some View {
        ExternalAudioImportView(captureIsActive: { capturing }) { prepared, title, date in
            let recording = try await PhoneExternalAudioImport.commit(prepared, title: title, date: date,
                context: context, captureIsActive: { capturing })
            let profile = ProcessingProfile(rawValue: profileRaw) ?? .balanced
            let preference = ProcessingPreference(rawValue: preferenceRaw) ?? .iPhoneFirst
            // Persist the job before dismissing; the existing app worker owns it.
            processing.enqueueAfterRecordingIsSaved(recording: recording, in: context, profile: profile, preference: preference)
            resources.refresh()
            Task {
                await processing.startAfterRecordingIsSaved(recording: recording, in: context, profile: profile, preference: preference,
                    policy: .init(schedule: ProcessingSchedule(rawValue: scheduleRaw) ?? .automatic,
                                  deferBelowTwentyPercent: deferBelowTwentyPercent),
                    resources: resources.processingSnapshot, locale: locale == "automatic" ? nil : Locale(identifier: locale))
                await cloud.syncIfNeeded(recording: recording, in: context, enabled: sync)
            }
            onImported(recording.id)
        }
    }
}
