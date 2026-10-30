import SwiftUI
import UIKit
import XCTest
@testable import Prometheus

@MainActor final class PhoneLibraryRestoreLayoutTests: XCTestCase {
    func testRestoreReviewAdaptsToAppearanceAndAccessibleText() async throws {
        let inspection = LibraryBackupInspection(createdAt: .now, sourceDevice: "Fixture", includesAudio: true,
            verifiedFileCount: 5, audioBytes: 100, meetings: [])
        let stage = LibraryBackupStage(directory: URL(fileURLWithPath: "/synthetic-unused"), inspection: inspection, documents: [], files: [])
        let plan = LibraryRestorePlan(id: UUID(), items: [.init(sourceID: UUID(), id: UUID(), title: "Planejamento — exemplo sintético",
            checksum: String(repeating: "0", count: 64), byteCount: 100, documentHash: "fixture")], skippedCount: 2, stage: stage)
        let scene = try await NativeAlertTestScene.connected(), previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; previous?.makeKeyAndVisible() }
        for (name, scheme, size): (String, ColorScheme, DynamicTypeSize) in [
            ("claro", .light, .large), ("escuro", .dark, .large), ("acessivel", .light, .accessibility5)
        ] {
            let view = NavigationStack {
                Form {
                    PhoneLibraryRestoreReview(plan: plan, busy: false, captureActive: false,
                        confirm: { XCTFail("Render não pode restaurar") })
                }.navigationTitle("Restaurar backup").navigationBarTitleDisplayMode(.inline)
            }.preferredColorScheme(scheme).environment(\.dynamicTypeSize, size)
            let host = UIHostingController(rootView: view)
            window.rootViewController = host; window.makeKeyAndVisible()
            try await Task.sleep(for: .milliseconds(180)); host.view.layoutIfNeeded()
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
            let attachment = XCTAttachment(image: image); attachment.name = "restore-\(name)"; attachment.lifetime = .keepAlways; add(attachment)
            XCTAssertGreaterThan(host.view.bounds.width, 0)
        }
    }
}
