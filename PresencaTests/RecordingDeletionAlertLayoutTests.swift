import Observation
import SwiftUI
import UIKit
import XCTest
@testable import Prometheus

@MainActor @Observable private final class AlertProbeState {
    var presentation: RecordingDeletionPresentation?
    var confirmedIDs: [UUID] = []
    var colorScheme: ColorScheme = .light
    var dynamicTypeSize: DynamicTypeSize = .large
}

private struct AlertProbeView: View {
    @Bindable var state: AlertProbeState
    var body: some View {
        NavigationStack {
            Text("Biblioteca de teste").frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(.systemBackground)).navigationTitle("Biblioteca")
        }
        .recordingDeletionAlert(presentation: $state.presentation) { state.confirmedIDs.append($0) }
        .preferredColorScheme(state.colorScheme)
        .environment(\.dynamicTypeSize, state.dynamicTypeSize)
    }
}

/// Renderiza o MESMO modificador usado pelas bibliotecas. Sem dados pessoais,
/// gravação, SwiftData ou CloudKit. As capturas ficam no resultado do Xcode.
@MainActor final class RecordingDeletionAlertLayoutTests: XCTestCase {
    func testNativeConfirmationFitsLightDarkAndAccessibilityText() async throws {
        let scene = try await NativeAlertTestScene.connected()
        let previousKeyWindow = scene.keyWindow
        let state = AlertProbeState()
        let host = UIHostingController(rootView: AlertProbeView(state: state))
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            state.presentation = nil
            window.isHidden = true
            previousKeyWindow?.makeKeyAndVisible()
        }
        for (name, style, size): (String, UIUserInterfaceStyle, UIContentSizeCategory) in [
            ("claro", .light, .large), ("escuro", .dark, .large),
            ("texto-acessivel", .light, .accessibilityExtraExtraExtraLarge)
        ] {
            host.overrideUserInterfaceStyle = style
            window.overrideUserInterfaceStyle = style
            window.traitOverrides.preferredContentSizeCategory = size
            host.traitOverrides.preferredContentSizeCategory = size
            state.colorScheme = style == .dark ? .dark : .light
            state.dynamicTypeSize = size.isAccessibilityCategory ? .accessibility5 : .large
            try await Task.sleep(for: .milliseconds(120))
            state.presentation = .confirmation(.init(id: UUID(), title: "Gravação sintética"))
            for _ in 0..<30 where host.presentedViewController == nil {
                try await Task.sleep(for: .milliseconds(50))
            }
            let alert = try XCTUnwrap(host.presentedViewController)
            try await Task.sleep(for: .milliseconds(300))
            alert.view.layoutIfNeeded()
            XCTAssertEqual(alert.traitCollection.userInterfaceStyle, style)
            let frame = alert.view.convert(alert.view.bounds, to: window)
            XCTAssertGreaterThan(frame.width, 0)
            XCTAssertGreaterThan(frame.height, 0)
            XCTAssertTrue(window.bounds.insetBy(dx: -1, dy: -1).contains(frame), "Alerta fora da tela: \(frame)")
            if let native = alert as? UIAlertController {
                XCTAssertEqual(native.actions.count, 2)
                XCTAssertTrue(native.actions.contains { $0.title == "Cancelar" && $0.style == .cancel })
                XCTAssertTrue(native.actions.contains { $0.title == "Excluir" && $0.style == .destructive })
            }
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            let attachment = XCTAttachment(image: image)
            attachment.name = "confirmacao-excluir-\(name)"
            attachment.lifetime = .keepAlways
            add(attachment)
            state.presentation = nil // cancelar nunca executa a exclusão
            for _ in 0..<30 where host.presentedViewController != nil {
                try await Task.sleep(for: .milliseconds(50))
            }
            XCTAssertNil(host.presentedViewController)
            XCTAssertTrue(state.confirmedIDs.isEmpty)
        }
    }
}
