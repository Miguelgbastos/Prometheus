#if os(iOS)
import EventKit
import Foundation
import Observation
import UIKit

nonisolated enum ApplePermissionApp: String, CaseIterable, Identifiable, Sendable {
    case calendar, reminders
    var id: String { rawValue }
    var title: String { self == .calendar ? "Calendário" : "Lembretes" }
    var detail: String {
        self == .calendar ? "Adicionar compromissos após sua revisão." : "Criar tarefas a partir das sugestões da reunião."
    }
    var symbol: String { self == .calendar ? "calendar" : "checklist" }
    var entity: EKEntityType { self == .calendar ? .event : .reminder }
}

nonisolated enum ApplePermissionState: Equatable, Sendable {
    case notRequested, allowed, denied, restricted, insufficient, unavailable
    enum Action: Equatable { case request, settings, none }
    var action: Action {
        switch self {
        case .notRequested: .request
        case .denied, .insufficient: .settings
        case .allowed, .restricted, .unavailable: .none
        }
    }
    var title: String {
        switch self {
        case .notRequested: "Permitir"
        case .allowed: "Permitido"
        case .denied, .insufficient: "Abrir Ajustes"
        case .restricted: "Restrito"
        case .unavailable: "Indisponível"
        }
    }
    static func resolve(_ status: EKAuthorizationStatus, app: ApplePermissionApp) -> Self {
        switch status {
        case .notDetermined: .notRequested
        case .fullAccess: .allowed
        case .writeOnly: app == .calendar ? .allowed : .insufficient
        case .denied: .denied
        case .restricted: .restricted
        @unknown default: .unavailable
        }
    }
}

@MainActor protocol AppleAppsAuthorizing {
    func status(for app: ApplePermissionApp) -> EKAuthorizationStatus
    func request(_ app: ApplePermissionApp) async throws
}

@MainActor final class SystemAppleAppsAuthorization: AppleAppsAuthorizing {
    private let store = EKEventStore()
    func status(for app: ApplePermissionApp) -> EKAuthorizationStatus { EKEventStore.authorizationStatus(for: app.entity) }
    func request(_ app: ApplePermissionApp) async throws {
        switch app {
        case .calendar: _ = try await store.requestWriteOnlyAccessToEvents()
        case .reminders: _ = try await store.requestFullAccessToReminders()
        }
    }
}

@MainActor @Observable final class AppleAppsPermissionsController {
    private(set) var states: [ApplePermissionApp: ApplePermissionState] = [:]
    private(set) var requesting: ApplePermissionApp?
    private(set) var message: String?
    private let authorization: any AppleAppsAuthorizing
    private let openSettings: @MainActor () async -> Bool
    init(authorization: any AppleAppsAuthorizing = SystemAppleAppsAuthorization(),
         openSettings: @escaping @MainActor () async -> Bool = {
             guard let url = URL(string: UIApplication.openSettingsURLString) else { return false }
             return await UIApplication.shared.open(url)
         }) {
        self.authorization = authorization; self.openSettings = openSettings
        refresh()
    }
    var allowedCount: Int { states.values.filter { $0 == .allowed }.count }
    func state(for app: ApplePermissionApp) -> ApplePermissionState { states[app] ?? .unavailable }
    func refresh() {
        let previous = states
        for app in ApplePermissionApp.allCases { states[app] = .resolve(authorization.status(for: app), app: app) }
        if previous != states { message = nil }
    }
    func activate(_ app: ApplePermissionApp) async {
        guard requesting == nil else { return }
        refresh(); message = nil
        switch state(for: app).action {
        case .none: return
        case .settings:
            requesting = app; defer { requesting = nil; refresh() }
            if !(await openSettings()) { message = "Não foi possível abrir os Ajustes. Abra Ajustes → Apps → Prometheus para revisar a permissão." }
        case .request:
            requesting = app; defer { requesting = nil; refresh() }
            do {
                try await authorization.request(app)
                refresh()
                if state(for: app) != .allowed { message = "A permissão de \(app.title) não foi concedida. Você pode revisá-la depois nos Ajustes." }
            } catch {
                message = "Não foi possível solicitar a permissão de \(app.title). Tente novamente mais tarde."
            }
        }
    }
}
#endif
