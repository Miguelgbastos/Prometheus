import SwiftUI
import UIKit
import XCTest
@testable import Prometheus

@MainActor final class LibraryBackupInspectionLayoutTests: XCTestCase {
    func testReviewWithSyntheticBackupAndAccessibleText() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("inspection-ui-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let document = LibraryBackupDocument(recordingID: UUID(), title: "Planejamento — exemplo sintético",
            createdAt: Date(timeIntervalSince1970: 1_700_000_000), startedAt: nil, endedAt: nil, duration: 15,
            timeZoneIdentifier: nil, notes: "", transcripts: [], speakers: [], analyses: [], results: [], selectedTranscriptID: nil)
        let archive = try LibraryBackupBuilder.build([.init(document: document, audio: [])], includeAudio: false,
            sourceDevice: "Fixture", root: root.appendingPathComponent("exports"))
        let controller = LibraryBackupInspectionController()
        controller.start(archive, captureIsActive: { false })
        let deadline = ContinuousClock.now + .seconds(5)
        while controller.isChecking && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(controller.result?.meetings.count, 1)
        let scene = try await NativeAlertTestScene.connected()
        let previous = scene.keyWindow, window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; previous?.makeKeyAndVisible() }
        for (name, scheme, size): (String, ColorScheme, DynamicTypeSize) in [
            ("claro", .light, .large), ("escuro", .dark, .large), ("acessivel", .light, .accessibility5)
        ] {
            let view = NavigationStack {
                Form { LibraryBackupInspectionContent(controller: controller, captureActive: false,
                    choose: { XCTFail("Render não pode selecionar arquivo pessoal") }) }
                    .navigationTitle("Verificar backup").navigationBarTitleDisplayMode(.inline)
            }.preferredColorScheme(scheme).environment(\.dynamicTypeSize, size)
            let host = UIHostingController(rootView: view)
            window.rootViewController = host; window.makeKeyAndVisible()
            try await Task.sleep(for: .milliseconds(180)); host.view.layoutIfNeeded()
            XCTAssertGreaterThan(host.view.bounds.width, 0)
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
            let attachment = XCTAttachment(image: image); attachment.name = "inspection-\(name)"; attachment.lifetime = .keepAlways; add(attachment)
            XCTAssertFalse(controller.isChecking)
        }
    }
}
