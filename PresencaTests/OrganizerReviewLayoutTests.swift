import SwiftUI
import UIKit
import XCTest
@testable import Prometheus

/// Renderiza somente formulários de produção com dados sintéticos. Não toca
/// em botões de permissão/criação e não abre iCloud ou gravações pessoais.
@MainActor final class OrganizerReviewLayoutTests: XCTestCase {
    func testNativeReviewFormsInLightDarkAndAccessibleText() async throws {
        let scene = try await NativeAlertTestScene.connected()
        let previous = scene.keyWindow
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("organizer-layout-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let service = AppleOrganizerService(root: root)
        let id = UUID()
        let metadata = MeetingOrganizerMetadata.make(intent: "event", kind: "followUp",
            quote: "Combinamos uma reunião amanhã às quinze horas na sala azul.", dateText: "amanhã",
            startTimeText: "às quinze horas", endTimeText: nil, location: "sala azul",
            context: .init(recordedAt: Date(timeIntervalSince1970: 1_792_760_400), timeZoneIdentifier: "America/Sao_Paulo"))
        let source = AppleOrganizerSuggestionSource(id: UUID(), kind: .followUp, text: "Reunião de revisão da proposta", dueDate: nil,
            organizer: metadata, sourceTimestamp: 10, assignee: nil)
        let suggestions = AppleOrganizerSuggestionPolicy.calendarSuggestions(from: [source], defaultStartDate: .now)
        let event = try XCTUnwrap(AppleOrganizerSuggestionPolicy.calendarEventDrafts(from: suggestions, recordingID: id).first)
        let taskSource = AppleOrganizerSuggestionSource(id: UUID(), kind: .actionItem, text: "Enviar proposta revisada para a equipe", dueDate: nil)
        let tasks = AppleOrganizerSuggestionPolicy.reminderDrafts(from: AppleOrganizerSuggestionPolicy.reminderSuggestions(from: [taskSource], defaultDate: .now), recordingID: id)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; previous?.makeKeyAndVisible() }
        for (name, style, size): (String, ColorScheme, DynamicTypeSize) in [
            ("claro", .light, .large), ("escuro", .dark, .large), ("acessivel", .light, .accessibility5)
        ] {
            for isEvent in [false, true] {
                let content: AnyView = isEvent
                    ? AnyView(AppleCalendarEventEditor(draft: event, service: service, sourceIsCurrent: { true }))
                    : AnyView(AppleReminderBatchComposer(batch: .init(reminders: tasks), service: service, sourceIsCurrent: { true }))
                let host = UIHostingController(rootView: content.preferredColorScheme(style).environment(\.dynamicTypeSize, size))
                window.rootViewController = host; window.makeKeyAndVisible()
                try await Task.sleep(for: .milliseconds(220))
                host.view.layoutIfNeeded()
                XCTAssertGreaterThan(host.view.bounds.width, 0)
                XCTAssertTrue(window.bounds.contains(host.view.convert(host.view.bounds, to: window)))
                let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
                let attachment = XCTAttachment(image: image)
                attachment.name = "revisao-\(isEvent ? "evento" : "tarefa")-\(name)"
                attachment.lifetime = .keepAlways; add(attachment)
                XCTAssertTrue(service.receipts.isEmpty)
                XCTAssertNil(service.historyError)
            }
        }
    }
}
