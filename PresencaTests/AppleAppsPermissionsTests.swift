import EventKit
import Foundation
import Testing
@testable import Prometheus

@MainActor final class AppleAuthorizationFixture: AppleAppsAuthorizing {
    var statuses: [ApplePermissionApp: EKAuthorizationStatus] = [.calendar: .notDetermined, .reminders: .notDetermined]
    var calls: [ApplePermissionApp] = []
    var fail = false
    var hold = false
    var grant = true
    func status(for app: ApplePermissionApp) -> EKAuthorizationStatus { statuses[app] ?? .notDetermined }
    func request(_ app: ApplePermissionApp) async throws {
        calls.append(app)
        if hold { try await Task.sleep(for: .milliseconds(100)) }
        if fail { throw URLError(.unknown) }
        statuses[app] = grant ? (app == .calendar ? .writeOnly : .fullAccess) : .denied
    }
}

@MainActor struct AppleAppsPermissionsTests {
    @Test(arguments: [ApplePermissionApp.calendar, .reminders])
    func resolvesActualAuthorizationWithoutAssumingAllAccessIsEquivalent(app: ApplePermissionApp) {
        #expect(ApplePermissionState.resolve(.notDetermined, app: app) == .notRequested)
        #expect(ApplePermissionState.resolve(.fullAccess, app: app) == .allowed)
        #expect(ApplePermissionState.resolve(.denied, app: app) == .denied)
        #expect(ApplePermissionState.resolve(.restricted, app: app) == .restricted)
        #expect(ApplePermissionState.resolve(.writeOnly, app: app) == (app == .calendar ? .allowed : .insufficient))
    }
    @Test func openingAndRefreshingNeverRequestsAnything() {
        let provider = AppleAuthorizationFixture()
        let controller = AppleAppsPermissionsController(authorization: provider, openSettings: { Issue.record("Não deve abrir Ajustes"); return false })
        controller.refresh(); controller.refresh()
        #expect(provider.calls.isEmpty && controller.allowedCount == 0)
        provider.statuses[.calendar] = .writeOnly; controller.refresh()
        #expect(controller.allowedCount == 1 && provider.calls.isEmpty)
    }
    @Test(arguments: [ApplePermissionApp.calendar, .reminders])
    func explicitRequestUpdatesOnlyTheChosenApp(app: ApplePermissionApp) async {
        let provider = AppleAuthorizationFixture(), controller = AppleAppsPermissionsController(authorization: provider, openSettings: { false })
        await controller.activate(app)
        #expect(provider.calls == [app])
        #expect(controller.state(for: app) == .allowed && controller.allowedCount == 1)
        #expect(controller.requesting == nil && controller.message == nil)
        await controller.activate(app)
        #expect(provider.calls == [app])
    }
    @Test func deniedAccessOpensSettingsOnlyAfterTapAndDoesNotRequestAgain() async {
        let provider = AppleAuthorizationFixture(); provider.statuses[.reminders] = .denied
        var opened = 0
        let controller = AppleAppsPermissionsController(authorization: provider, openSettings: { opened += 1; return true })
        #expect(opened == 0)
        await controller.activate(.reminders)
        #expect(opened == 1 && provider.calls.isEmpty)
        provider.statuses[.reminders] = .fullAccess; controller.refresh()
        #expect(controller.state(for: .reminders) == .allowed && controller.allowedCount == 1)
    }
    @Test func restrictionNeverTriggersRequestOrSettings() async {
        let provider = AppleAuthorizationFixture(); provider.statuses[.calendar] = .restricted
        let controller = AppleAppsPermissionsController(authorization: provider, openSettings: { Issue.record("Não deve abrir Ajustes"); return false })
        await controller.activate(.calendar)
        #expect(provider.calls.isEmpty && controller.state(for: .calendar) == .restricted)
    }
    @Test func refusalAndErrorsNeverBecomeAllowed() async {
        let provider = AppleAuthorizationFixture(); provider.grant = false
        let controller = AppleAppsPermissionsController(authorization: provider, openSettings: { false })
        await controller.activate(.calendar)
        #expect(controller.state(for: .calendar) == .denied && controller.message != nil)
        provider.fail = true
        await controller.activate(.reminders)
        #expect(controller.state(for: .reminders) == .notRequested && controller.message != nil && controller.requesting == nil)
        await controller.activate(.calendar)
        #expect(controller.message?.contains("Não foi possível abrir") == true)
        provider.statuses[.calendar] = .writeOnly; controller.refresh()
        #expect(controller.message == nil && controller.allowedCount == 1)
    }
    @Test func rapidTapsCannotShowTwoPermissionRequests() async {
        let provider = AppleAuthorizationFixture(); provider.hold = true
        let controller = AppleAppsPermissionsController(authorization: provider, openSettings: { false })
        let first = Task { await controller.activate(.calendar) }
        while provider.calls.isEmpty { await Task.yield() }
        await controller.activate(.reminders)
        await first.value
        #expect(provider.calls == [.calendar] && controller.requesting == nil)
    }
}
