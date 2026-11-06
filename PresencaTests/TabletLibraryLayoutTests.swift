import AVFoundation
import SwiftData
import SwiftUI
import UIKit
import XCTest
@testable import Prometheus

@MainActor final class TabletLibraryLayoutTests: XCTestCase {
    func testTabletLibraryAndMeetingSectionsRenderAtWideAndNarrowWidths() async throws {
        let container = try ModelContainer(for: Recording.self, AudioAsset.self, Transcript.self, TranscriptSegment.self,
            Speaker.self, MeetingAnalysis.self, AnalysisItem.self, ProcessingJob.self, ProcessingResult.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        let fixtureURL = FileManager.default.temporaryDirectory.appendingPathComponent("tablet-\(UUID()).caf")
        defer { try? FileManager.default.removeItem(at: fixtureURL) }
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48_000))
        buffer.frameLength = 48_000
        buffer.floatChannelData![0].initialize(repeating: 0, count: 48_000)
        do {
            let file = try AVAudioFile(forWriting: fixtureURL, settings: format.settings)
            try file.write(from: buffer)
        }
        let recording = Recording(title: "Planejamento da equipe", duration: 3, originalAudioPath: fixtureURL.path)
        recording.notes = "Notas sintéticas da reunião."
        container.mainContext.insert(recording)
        try container.mainContext.save()
        let scene = try await NativeAlertTestScene.connected()
        let engine = RecordingEngine()
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; previous?.makeKeyAndVisible() }
        for (name, width, height, selected, section, scheme): (String, CGFloat, CGFloat, Bool, TabletMeetingSection, ColorScheme) in [
            ("biblioteca", 1194, 834, false, .overview, .light),
            ("reuniao", 1194, 834, true, .overview, .light),
            ("transcricao", 1194, 834, true, .transcript, .dark),
            ("falantes", 834, 1194, true, .speakers, .light),
            ("resultados", 1194, 834, true, .results, .light),
            ("texto-acessivel", 834, 1194, true, .overview, .light),
            ("janela-estreita", 390, 834, true, .overview, .light)
        ] {
            window.frame = CGRect(x: 0, y: 0, width: width, height: height)
            let content = TabletLibraryView(selectedRecordingID: selected ? recording.id : nil, initialSection: section)
                .modelContainer(container).environment(engine).environment(ProcessingCoordinator())
                .environment(CloudRecordingSyncCoordinator(transport: OfflinePhoneCloudTransport())).preferredColorScheme(scheme)
                .environment(\.locale, Locale(identifier: "pt_BR"))
                .environment(\.horizontalSizeClass, width < 600 ? .compact : .regular)
                .environment(\.dynamicTypeSize, name == "texto-acessivel" ? .accessibility3 : .large)
            let host = UIHostingController(rootView: content)
            window.rootViewController = host; window.makeKeyAndVisible()
            try await Task.sleep(for: .milliseconds(300)); host.view.layoutIfNeeded()
            XCTAssertGreaterThan(host.view.bounds.width, 0)
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            let attachment = XCTAttachment(image: image)
            attachment.name = "ipad-\(name)"; attachment.lifetime = .keepAlways; add(attachment)
            XCTAssertEqual(try container.mainContext.fetchCount(FetchDescriptor<Recording>()), 1)
            XCTAssertFalse(engine.isCapturing, "Render não deve abrir microfone")
        }
    }

    func testRecordingControlRendersReadyAndBusyWithoutOpeningMicrophone() async throws {
        let scene = try await NativeAlertTestScene.connected()
        let window = UIWindow(windowScene: scene), previous = scene.keyWindow
        defer { window.isHidden = true; previous?.makeKeyAndVisible() }
        let host = UIHostingController(rootView: VStack(spacing: 30) {
            RecordingStartButton { XCTFail("Captura não deve iniciar durante render") }
            RecordingStartButton(busy: true) { XCTFail("Controle ocupado não deve iniciar") }
        })
        window.rootViewController = host; window.makeKeyAndVisible()
        try await Task.sleep(for: .milliseconds(150)); host.view.layoutIfNeeded()
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let attachment = XCTAttachment(image: image); attachment.name = "controle-gravar"
        attachment.lifetime = .keepAlways; add(attachment)
    }
}
