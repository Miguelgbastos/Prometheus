import CloudKit
import Foundation
import Observation

nonisolated enum UserSettingsField: String, Codable, CaseIterable, Sendable { case outputLanguage, template }
nonisolated struct UserSettingsEdit: Codable, Equatable, Sendable {
    let field: UserSettingsField
    let value: String
    let revision: UUID
    var isValid: Bool {
        switch field {
        case .outputLanguage: AnalysisOutputLanguage(rawValue: value) != nil
        case .template: AnalysisTemplate(rawValue: value) != nil
        }
    }
}
nonisolated struct UserSettingsDocument: Codable, Equatable, Sendable {
    var schemaVersion = 1
    var configuration = MeetingAnalysisConfiguration()
    mutating func apply(_ edit: UserSettingsEdit) throws {
        guard edit.isValid else { throw UserSettingsFailure.invalid }
        switch edit.field {
        case .outputLanguage: configuration.outputLanguage = AnalysisOutputLanguage(rawValue: edit.value)!
        case .template: configuration.template = AnalysisTemplate(rawValue: edit.value)!
        }
    }
    static func decode(_ data: Data) throws -> Self {
        guard data.count <= 16_384 else { throw UserSettingsFailure.invalid }
        let value = try JSONDecoder().decode(Self.self, from: data)
        guard value.schemaVersion == 1, value.configuration.isValid else { throw UserSettingsFailure.invalid }
        return value
    }
}
nonisolated enum UserSettingsFailure: Error { case invalid, conflict }
nonisolated protocol UserSettingsTransport: Sendable {
    func exchange(_ edits: [UserSettingsEdit]) async throws -> UserSettingsDocument
}

/// Dedicated record in the private database. No device settings or arbitrary keys.
actor CloudUserSettingsTransport: UserSettingsTransport {
    func exchange(_ edits: [UserSettingsEdit]) async throws -> UserSettingsDocument {
        guard edits.count <= 2, Set(edits.map(\.field)).count == edits.count, edits.allSatisfy(\.isValid) else { throw UserSettingsFailure.invalid }
        // Lazy construction keeps offline views and the XCTest host independent of iCloud.
        let database = CKContainer(identifier: "iCloud.com.miguelbastos.prometheus.sync").privateCloudDatabase
        let id = CKRecord.ID(recordName: "prometheus-user-settings-v1")
        for _ in 0..<5 {
            try Task.checkCancellation()
            let record: CKRecord
            do { record = try await database.record(for: id) }
            catch let error as CKError where error.code == .unknownItem {
                if edits.isEmpty { return .init() } // A new device never publishes defaults.
                record = CKRecord(recordType: "PrometheusUserSettings", recordID: id)
            }
            var document: UserSettingsDocument
            if let payload = record["payload"] {
                guard let data = payload as? Data else { throw UserSettingsFailure.invalid }
                document = try UserSettingsDocument.decode(data)
            } else {
                guard record.recordChangeTag == nil else { throw UserSettingsFailure.invalid }
                document = .init()
            }
            guard !edits.isEmpty else { return document }
            for edit in edits { try document.apply(edit) }
            record["payload"] = try JSONEncoder().encode(document) as NSData
            do {
                let result = try await database.modifyRecords(saving: [record], deleting: [], savePolicy: .ifServerRecordUnchanged, atomically: false)
                guard let saved = result.saveResults[id] else { throw UserSettingsFailure.conflict }
                _ = try saved.get()
                return document
            } catch let error as CKError where error.code == .serverRecordChanged { continue }
        }
        throw UserSettingsFailure.conflict
    }
}

@MainActor @Observable final class UserSettingsStore {
    static let shared = UserSettingsStore()
    private(set) var configuration = MeetingAnalysisConfiguration()
    private(set) var status: String?
    private(set) var isSyncing = false
    private var pending: [UserSettingsEdit] = []
    private let defaults: UserDefaults
    private let transport: any UserSettingsTransport
    private let key = "prometheus.user-settings.v1"
    private var unreadableCache = false
    private struct Cache: Codable { let schemaVersion: Int; let configuration: MeetingAnalysisConfiguration; let pending: [UserSettingsEdit] }

    init(defaults: UserDefaults = .standard, transport: any UserSettingsTransport = CloudUserSettingsTransport()) {
        self.defaults = defaults
        self.transport = transport
        if let data = defaults.data(forKey: key) {
            if data.count <= 16_384, let cached = try? JSONDecoder().decode(Cache.self, from: data), cached.schemaVersion == 1, cached.configuration.isValid,
               cached.pending.count <= 2, cached.pending.allSatisfy(\.isValid), Set(cached.pending.map(\.field)).count == cached.pending.count {
                configuration = cached.configuration
                pending = cached.pending
            } else {
                unreadableCache = true
                status = "Preferências locais incompatíveis. Nenhum valor foi enviado ao iCloud."
            }
        }
    }

    func setLanguage(_ value: AnalysisOutputLanguage) { update(.outputLanguage, value: value.rawValue) }
    func setTemplate(_ value: AnalysisTemplate) { update(.template, value: value.rawValue) }
    private func update(_ field: UserSettingsField, value: String) {
        // Preserve a future/corrupt cache instead of replacing it with defaults.
        guard !unreadableCache else { return }
        let edit = UserSettingsEdit(field: field, value: value, revision: UUID())
        var next = UserSettingsDocument(configuration: configuration)
        guard (try? next.apply(edit)) != nil, next.configuration != configuration else { return }
        configuration = next.configuration
        pending.removeAll { $0.field == field }
        pending.append(edit)
        persist()
        status = "Preferência salva neste aparelho; aguardando sincronização."
    }

    func synchronize(enabled: Bool) async {
        guard enabled, !isSyncing, !unreadableCache else { return }
        isSyncing = true
        defer { isSyncing = false }
        let sent = pending
        do {
            let remote = try await transport.exchange(sent)
            guard remote.schemaVersion == 1, remote.configuration.isValid else { throw UserSettingsFailure.invalid }
            try Task.checkCancellation()
            let sentIDs = Set(sent.map(\.revision))
            pending.removeAll { sentIDs.contains($0.revision) }
            var merged = remote
            // Edits made while the network was suspended take precedence locally
            // and remain pending. Different fields merge without device clocks.
            for edit in pending { try merged.apply(edit) }
            configuration = merged.configuration
            persist()
            status = pending.isEmpty ? "Preferências sincronizadas com o iCloud privado." : "Alteração local aguardando sincronização."
        } catch {
            status = "Preferências salvas neste aparelho. A sincronização será tentada novamente."
        }
    }
    private func persist() {
        if let data = try? JSONEncoder().encode(Cache(schemaVersion: 1, configuration: configuration, pending: pending)) {
            defaults.set(data, forKey: key)
        }
    }
}
