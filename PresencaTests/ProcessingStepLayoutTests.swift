import SwiftUI
import UIKit
import XCTest
import Observation
@testable import Prometheus

@MainActor @Observable private final class StepLayoutState {
    var progress = ProcessingStepProgress()
    var size = DynamicTypeSize.large
}

private struct StepLayoutProbe: View {
    @Bindable var state: StepLayoutState
    var body: some View {
        ScrollView {
            ProcessingStepStatusView(progress: state.progress,
                detail: state.progress.stage == .transcription ? "Trecho 2 de 4 • 12:00 de 20:00" : "Etapas concluídas permanecem salvas.")
                .padding()
        }.environment(\.dynamicTypeSize, state.size)
    }
}

@MainActor final class ProcessingStepLayoutTests: XCTestCase {
    func testStageContentRendersWithoutOverallPercentage() async throws {
        let scene = try await NativeAlertTestScene.connected()
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let state = StepLayoutState()
        let host = UIHostingController(rootView: StepLayoutProbe(state: state))
        window.rootViewController = host; window.makeKeyAndVisible()
        defer { window.isHidden = true; previous?.makeKeyAndVisible() }
        for size in [DynamicTypeSize.large, .accessibility5] {
            for stage in [ProcessingStepProgress.Stage.preparing, .transcription, .speakers] {
                let progress = ProcessingStepProgress(stage: stage, fraction: 0.6)
                state.progress = progress; state.size = size
                try await Task.sleep(for: .milliseconds(80))
                XCTAssertGreaterThan(host.view.bounds.width, 0)
                let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                    window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                }
                let attachment = XCTAttachment(image: image)
                attachment.name = "processamento-\(stage)-\(size)"; attachment.lifetime = .keepAlways; add(attachment)
                XCTAssertEqual(progress.fraction != nil, stage == .transcription)
            }
        }
    }
}
