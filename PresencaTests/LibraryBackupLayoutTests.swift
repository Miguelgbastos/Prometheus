import SwiftUI
import UIKit
import XCTest
@testable import Prometheus

@MainActor final class LibraryBackupLayoutTests: XCTestCase {
    func testNativeBackupReviewInLightDarkAndAccessibleText() async throws {
        let scene = try await NativeAlertTestScene.connected()
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; previous?.makeKeyAndVisible() }
        for (name, scheme, size): (String, ColorScheme, DynamicTypeSize) in [
            ("claro", .light, .large), ("escuro", .dark, .large), ("acessivel", .light, .accessibility5)
        ] {
            for includeAudio in [true, false] {
                let controller = LibraryBackupController()
                let content = NavigationStack {
                    Form {
                        LibraryBackupSection(controller: controller, includeAudio: .constant(includeAudio),
                            recordingCount: 2, captureActive: false,
                            start: { XCTFail("Render não pode iniciar exportação") },
                            save: { _ in XCTFail("Render não pode compartilhar") })
                    }.navigationTitle("Exportar biblioteca").navigationBarTitleDisplayMode(.inline)
                }.preferredColorScheme(scheme).environment(\.dynamicTypeSize, size)
                let host = UIHostingController(rootView: content)
                window.rootViewController = host; window.makeKeyAndVisible()
                try await Task.sleep(for: .milliseconds(180))
                host.view.layoutIfNeeded()
                XCTAssertGreaterThan(host.view.bounds.width, 0)
                XCTAssertTrue(window.bounds.contains(host.view.convert(host.view.bounds, to: window)))
                let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
                let attachment = XCTAttachment(image: image)
                attachment.name = "backup-\(includeAudio ? "com-audio" : "textos")-\(name)"
                attachment.lifetime = .keepAlways; add(attachment)
                XCTAssertNil(controller.preparedURL)
                XCTAssertFalse(controller.isPreparing)
            }
        }
    }
}
