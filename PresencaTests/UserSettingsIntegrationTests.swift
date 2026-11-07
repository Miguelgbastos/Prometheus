import Foundation
import SwiftData
import SwiftUI
import UIKit
import XCTest
@testable import Prometheus

private actor OfflineSettingsTransport: UserSettingsTransport {
    func exchange(_ edits: [UserSettingsEdit]) async throws -> UserSettingsDocument { throw URLError(.notConnectedToInternet) }
}
@MainActor final class UserSettingsIntegrationTests: XCTestCase {
    func testAnalysisConfigurationPersistsWithSwiftDataAndCloudPayload() throws {
        let container = try ModelContainer(for: Recording.self, AudioAsset.self, Transcript.self, TranscriptSegment.self,
            Speaker.self, MeetingAnalysis.self, AnalysisItem.self, ProcessingJob.self, ProcessingResult.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        let configuration = MeetingAnalysisConfiguration(outputLanguage: .english, template: .executive)
        let analysis = MeetingAnalysis(summary: "Synthetic summary.")
        analysis.configurationData = try JSONEncoder().encode(configuration)
        container.mainContext.insert(analysis)
        try container.mainContext.save()
        let stored = try XCTUnwrap(container.mainContext.fetch(FetchDescriptor<MeetingAnalysis>()).first)
        let cloud = CloudMeetingAnalysis(stored)
        XCTAssertEqual(cloud.configuration, configuration)
        let restored = try JSONDecoder().decode(CloudMeetingAnalysis.self, from: JSONEncoder().encode(cloud))
        XCTAssertEqual(restored.configuration, configuration)
        let legacy = Data(#"{"id":"00000000-0000-0000-0000-000000000001","summary":"Legacy","items":[]}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(CloudMeetingAnalysis.self, from: legacy).configuration)
    }
    func testPreferencesSectionRendersOnPhoneAndTabletWithoutCloud() async throws {
        let suite = "prometheus-checks-settings-ui-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = UserSettingsStore(defaults: defaults, transport: OfflineSettingsTransport())
        store.setTemplate(.actions)
        let scene = try await NativeAlertTestScene.connected()
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; previous?.makeKeyAndVisible() }
        for (width, height): (CGFloat, CGFloat) in [(390, 844), (834, 1194)] {
            let content = Form { AnalysisPreferencesSection(settings: store) }
                .environment(\.locale, Locale(identifier: "pt_BR"))
            let host = UIHostingController(rootView: content)
            window.frame = CGRect(x: 0, y: 0, width: width, height: height)
            window.rootViewController = host; window.makeKeyAndVisible()
            try await Task.sleep(for: .milliseconds(150)); host.view.layoutIfNeeded()
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
            let attachment = XCTAttachment(image: image)
            attachment.name = "analysis-preferences-\(Int(width))"; attachment.lifetime = .keepAlways; add(attachment)
            XCTAssertEqual(store.configuration.template, .actions)
            XCTAssertFalse(store.isSyncing)
        }
    }
}
