import SwiftUI
import UIKit
import XCTest
@testable import Prometheus

/// Captura os controles reais de revisão sem SwiftData, rede ou gravações.
@MainActor final class MeetingMetadataLayoutTests: XCTestCase {
    func testConflictControlsRenderAcrossAppearanceAndTextSizes() async throws {
        let scene = try await NativeAlertTestScene.connected()
        let previous = scene.keyWindow
        var state = MeetingMetadataState(baseline: .init(title: "Original", notes: "Notas originais"))
        state.conflicts["title"] = .init(remoteValue: "Título alterado no Mac", remoteVersion: UUID())
        state.conflicts["notes"] = .init(remoteValue: String(repeating: "Notas remotas para revisão. ", count: 50), remoteVersion: UUID())
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; previous?.makeKeyAndVisible() }
        for (name, style, size): (String, UIUserInterfaceStyle, DynamicTypeSize) in [
            ("claro", .light, .large), ("escuro", .dark, .large), ("acessivel", .light, .accessibility5)
        ] {
            let content = NavigationStack {
                ScrollView {
                    MeetingMetadataConflictView(local: .init(title: "Título editado neste iPhone", notes: "Minhas notas"), state: state) { _, _, _ in }
                        .padding()
                }.navigationTitle("Edições a revisar").navigationBarTitleDisplayMode(.inline)
            }.environment(\.dynamicTypeSize, size).preferredColorScheme(style == .dark ? .dark : .light)
            let host = UIHostingController(rootView: content)
            window.rootViewController = host; window.makeKeyAndVisible()
            window.overrideUserInterfaceStyle = style
            try await Task.sleep(for: .milliseconds(200))
            XCTAssertGreaterThan(host.view.bounds.width, 0)
            attach(window, name: "metadados-\(name)")
            if size.isAccessibilitySize, let scroll = scrollViews(in: host.view).first(where: { $0.contentSize.height > $0.bounds.height }) {
                scroll.setContentOffset(CGPoint(x: 0, y: max(0, scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)), animated: false)
                try await Task.sleep(for: .milliseconds(150))
                attach(window, name: "metadados-acessivel-final")
            }
        }
    }
    private func attach(_ window: UIWindow, name: String) {
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
        let attachment = XCTAttachment(image: image); attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
    private func scrollViews(in view: UIView) -> [UIScrollView] {
        (view as? UIScrollView).map { [$0] } ?? view.subviews.flatMap { scrollViews(in: $0) }
    }
}
