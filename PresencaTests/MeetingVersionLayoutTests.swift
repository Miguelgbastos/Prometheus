import Observation
import SwiftUI
import UIKit
import XCTest
@testable import Prometheus

@MainActor @Observable private final class VersionProbeState {
    var presentation: MeetingVersionPresentation?
    var callbacks = 0
    var style: ColorScheme = .light
    var size: DynamicTypeSize = .large
    var showChoice = false
}

private struct VersionProbe: View {
    @Bindable var state: VersionProbeState
    let target: MeetingVersionTarget
    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                List {
                    Section("Transcrição") {
                        MeetingVersionHeader(isMac: true, disabled: false) { state.presentation = .restore(nil) }
                        Text("Texto sintético da reunião, sem conteúdo pessoal.")
                    }
                    Section("Resultados") {
                        MeetingVersionChoiceButton { state.presentation = .choose(target) }
                            .id("choice-control")
                    }
                }
                .onChange(of: state.showChoice) { _, show in
                    if show { proxy.scrollTo("choice-control", anchor: .top) }
                }
            }
            .navigationTitle("Versões de teste")
        }
        .meetingVersionConfirmation(presentation: $state.presentation,
            onChoose: { _ in state.callbacks += 1 }, onRestore: { _ in state.callbacks += 1 })
        .preferredColorScheme(state.style).environment(\.dynamicTypeSize, state.size)
    }
}

/// Renderiza os controles e alertas de produção. Não abre banco, iCloud,
/// seletor de exportação ou apps Lembretes/Calendário.
@MainActor final class MeetingVersionLayoutTests: XCTestCase {
    func testVersionControlsAndConfirmationsFitLightDarkAndAccessibleText() async throws {
        let scene = try await NativeAlertTestScene.connected()
        let previous = scene.keyWindow
        let recording = Recording(title: "Sintética", duration: 12, originalAudioPath: "fixture.m4a")
        let target = MeetingVersionTarget(recordingID: recording.id, resultID: UUID(), revisionID: UUID(), audioIdentity: .init(recording))
        let state = VersionProbeState()
        let host = UIHostingController(rootView: VersionProbe(state: state, target: target))
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host; window.makeKeyAndVisible()
        defer { state.presentation = nil; window.isHidden = true; previous?.makeKeyAndVisible() }
        for (name, style, size): (String, UIUserInterfaceStyle, UIContentSizeCategory) in [
            ("claro", .light, .large), ("escuro", .dark, .large), ("acessivel", .light, .accessibilityExtraExtraExtraLarge)
        ] {
            window.overrideUserInterfaceStyle = style; host.overrideUserInterfaceStyle = style
            window.traitOverrides.preferredContentSizeCategory = size
            host.traitOverrides.preferredContentSizeCategory = size
            state.style = style == .dark ? .dark : .light
            state.size = size.isAccessibilityCategory ? .accessibility5 : .large
            try await Task.sleep(for: .milliseconds(150))
            attach(window, name: "versao-controles-\(name)")
            if size.isAccessibilityCategory {
                state.showChoice = true
                try await Task.sleep(for: .milliseconds(300))
                attach(window, name: "versao-botao-acessivel")
            }
            for restoring in [false, true] {
                state.presentation = restoring ? .restore(UUID()) : .choose(target)
                for _ in 0..<30 where host.presentedViewController == nil { try await Task.sleep(for: .milliseconds(50)) }
                let alert = try XCTUnwrap(host.presentedViewController)
                try await Task.sleep(for: .milliseconds(300))
                alert.view.layoutIfNeeded()
                let frame = alert.view.convert(alert.view.bounds, to: window)
                XCTAssertTrue(window.bounds.insetBy(dx: -1, dy: -1).contains(frame))
                XCTAssertGreaterThan(frame.width, 0)
                XCTAssertEqual(alert.traitCollection.userInterfaceStyle, style)
                if size.isAccessibilityCategory {
                    XCTAssertTrue(scrollViews(in: alert.view).contains { $0.contentSize.height > $0.bounds.height },
                        "A mensagem ampliada precisa permitir rolagem")
                }
                if let native = alert as? UIAlertController {
                    XCTAssertEqual(native.actions.count, 2)
                    XCTAssertTrue(native.actions.contains { $0.title == "Cancelar" && $0.style == .cancel })
                    XCTAssertTrue(native.actions.contains { $0.title == (restoring ? "Voltar ao iPhone" : "Usar versão do Mac") })
                }
                attach(window, name: "versao-\(restoring ? "restaurar" : "escolher")-\(name)")
                state.presentation = nil
                for _ in 0..<30 where host.presentedViewController != nil { try await Task.sleep(for: .milliseconds(50)) }
                XCTAssertNil(host.presentedViewController)
                XCTAssertEqual(state.callbacks, 0)
            }
        }
    }

    private func attach(_ window: UIWindow, name: String) {
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
        let attachment = XCTAttachment(image: image)
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }

    private func scrollViews(in view: UIView) -> [UIScrollView] {
        (view as? UIScrollView).map { [$0] } ?? view.subviews.flatMap { scrollViews(in: $0) }
    }
}

/// Em uma partida fria, XCTest pode começar antes de scene(_:willConnectTo:).
/// Espera limitada, sem ignorar o teste nem criar uma cena artificial.
@MainActor enum NativeAlertTestScene {
    static func connected() async throws -> UIWindowScene {
        for _ in 0..<100 {
            if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first { return scene }
            try await Task.sleep(for: .milliseconds(50))
        }
        return try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first,
            "A janela de teste não foi conectada em cinco segundos")
    }
}
