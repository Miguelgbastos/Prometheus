import SwiftUI
import UIKit
import XCTest
@testable import Prometheus

@MainActor final class RecordingLiveActivityLayoutTests: XCTestCase {
    func testLongDurationContentFitsLockScreenSizes() async throws {
        let scene = try await NativeAlertTestScene.connected()
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; previous?.makeKeyAndVisible() }
        for width in [320.0, 371.0, 408.0] {
            for size in [DynamicTypeSize.large, .accessibility5] {
                for phase in [PrometheusRecordingActivityAttributes.Phase.recording, .paused, .interrupted] {
                    let state = PrometheusRecordingActivityAttributes.ContentState(phase: phase,
                        elapsed: 359_999, timerStart: phase == .recording ? .now.addingTimeInterval(-359_999) : nil)
                    let content = LockScreenRecordingView(state: state)
                        .foregroundStyle(.white).background(.black)
                        .environment(\.dynamicTypeSize, size).preferredColorScheme(.dark)
                    let host = UIHostingController(rootView: content)
                    // A ActivityConfiguration não recebe as safe areas da tela
                    // cheia que um UIHostingController de app herda por padrão.
                    host.safeAreaRegions = []
                    window.rootViewController = host
                    window.makeKeyAndVisible()
                    let measured = host.sizeThatFits(in: CGSize(width: width, height: 1_000))
                    XCTAssertLessThanOrEqual(measured.width, width + 1, "Controle fora do cartão: \(phase), \(size)")
                    XCTAssertLessThanOrEqual(measured.height, 160, "Atividade cortada pelo iOS: \(phase), \(size)")
                    XCTAssertGreaterThanOrEqual(measured.height, 44)
                    host.view.frame = CGRect(origin: .zero, size: measured)
                    host.view.layoutIfNeeded()
                    try await Task.sleep(for: .milliseconds(60))
                    if width == 320 {
                        let image = UIGraphicsImageRenderer(size: measured).image { _ in
                            host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
                        }
                        let attachment = XCTAttachment(image: image)
                        attachment.name = "atividade-\(phase.rawValue)-\(size)"
                        attachment.lifetime = .keepAlways; add(attachment)
                    }
                }
            }
        }
    }

    func testElapsedFormattingBoundsAndFullStateLabels() {
        XCTAssertEqual(formattedElapsed(7_200), "2:00:00")
        XCTAssertEqual(formattedElapsed(359_999), "99:59:59")
        XCTAssertEqual(formattedElapsed(.infinity), "00:00")
        XCTAssertEqual(formattedElapsed(-10), "00:00")
        XCTAssertEqual(phaseLabel(.paused), "Gravação pausada")
        XCTAssertEqual(phaseLabel(.interrupted), "Gravação interrompida")
    }

    func testTwoHourRecordingFitsCompactRowInBothAppearances() async throws {
        let scene = try await NativeAlertTestScene.connected()
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; previous?.makeKeyAndVisible() }
        for scheme in [ColorScheme.light, .dark] {
            let state = PrometheusRecordingActivityAttributes.ContentState(phase: .recording,
                elapsed: 7_200, timerStart: .now.addingTimeInterval(-7_200))
            let host = UIHostingController(rootView: LockScreenRecordingView(state: state)
                .foregroundStyle(.white).background(.black)
                .environment(\.dynamicTypeSize, .large).preferredColorScheme(scheme))
            host.safeAreaRegions = []
            window.rootViewController = host; window.makeKeyAndVisible()
            let measured = host.sizeThatFits(in: CGSize(width: 371, height: 1_000))
            XCTAssertLessThanOrEqual(measured.width, 372)
            XCTAssertLessThanOrEqual(measured.height, 100, "Reunião típica deve caber em uma linha")
            host.view.frame = CGRect(origin: .zero, size: measured)
            host.view.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(60))
            let image = UIGraphicsImageRenderer(size: measured).image { _ in
                host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
            }
            let attachment = XCTAttachment(image: image)
            attachment.name = "atividade-2h-\(scheme)"; attachment.lifetime = .keepAlways; add(attachment)
        }
    }
}
