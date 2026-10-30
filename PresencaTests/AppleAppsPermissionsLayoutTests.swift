import EventKit
import SwiftUI
import UIKit
import XCTest
@testable import Prometheus

@MainActor final class AppleAppsPermissionsLayoutTests: XCTestCase {
    func testPermissionsFitLightDarkAndAccessibleTextWithoutRealRequests() async throws {
        let provider = AppleAuthorizationFixture()
        let controller = AppleAppsPermissionsController(authorization: provider, openSettings: { XCTFail("Não abrir Ajustes reais"); return false })
        let scene = try await NativeAlertTestScene.connected()
        let previous = scene.keyWindow, window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; previous?.makeKeyAndVisible() }
        for (name, scheme, size, allowed): (String, ColorScheme, DynamicTypeSize, Bool) in [
            ("claro-pendente", .light, .large, false), ("escuro-permitido", .dark, .large, true),
            ("acessivel", .light, .accessibility5, false)
        ] {
            provider.statuses = [.calendar: allowed ? .writeOnly : .notDetermined, .reminders: allowed ? .fullAccess : .denied]
            controller.refresh()
            let view = NavigationStack { AppleAppsPermissionsContent(controller: controller) { _ in XCTFail("Não solicitar permissões reais") } }
                .preferredColorScheme(scheme).environment(\.dynamicTypeSize, size).environment(\.locale, Locale(identifier: "pt_BR"))
            let host = UIHostingController(rootView: view)
            window.rootViewController = host; window.makeKeyAndVisible()
            try await Task.sleep(for: .milliseconds(220)); host.view.layoutIfNeeded()
            XCTAssertGreaterThan(host.view.bounds.width, 0)
            let screenshot = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
            let attachment = XCTAttachment(image: screenshot); attachment.name = "apps-apple-\(name)"; attachment.lifetime = .keepAlways; add(attachment)
            XCTAssertEqual(provider.calls.count, 0)
            XCTAssertEqual(controller.allowedCount, allowed ? 2 : 0)
        }
    }
}
