import SwiftData
import SwiftUI
import UIKit
import XCTest
@testable import Prometheus

/// Usa a LibraryView de produção e a exclusão durável real, com banco em
/// memória e iCloud desativado. Não exclui gravações pessoais nem cria áudio.
@MainActor final class LibraryDeletionFlowTests: XCTestCase {
    private func container() throws -> ModelContainer {
        try ModelContainer(for: Recording.self, AudioAsset.self, Transcript.self, TranscriptSegment.self,
            Speaker.self, MeetingAnalysis.self, AnalysisItem.self, ProcessingJob.self, ProcessingResult.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
    }

    private func fixture(_ context: ModelContext, title: String) throws -> Recording {
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: true)
        let item = Recording(title: title, duration: 4,
            originalAudioPath: support.appendingPathComponent("OriginalAudio/missing-\(UUID()).m4a").path)
        context.insert(item); try context.save()
        return item
    }

    private func collection(in view: UIView) -> UICollectionView? {
        if let list = view as? UICollectionView { return list }
        return view.subviews.lazy.compactMap { self.collection(in: $0) }.first
    }

    private func settle() async throws { try await Task.sleep(for: .milliseconds(350)) }

    private func readyAlert(_ host: UIViewController) async throws -> UIViewController {
        for _ in 0..<100 {
            if let alert = host.presentedViewController, alert.view.window != nil,
               !alert.isBeingPresented, alert.transitionCoordinator == nil { return alert }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("O alerta não terminou a apresentação em dois segundos")
        return try XCTUnwrap(host.presentedViewController)
    }

    private func dismissAlert(_ host: UIViewController) async throws {
        let alert = try await readyAlert(host)
        alert.dismiss(animated: false)
        for _ in 0..<100 where host.presentedViewController != nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNil(host.presentedViewController)
    }

    func testCancelThenDeleteRowsAndLastItemWithoutReplacingNativeList() async throws {
        let db = try container(), context = db.mainContext
        let recordings = try (1...3).map { try fixture(context, title: "Reunião sintética \($0)") }
        let rows = recordings.map(LibraryRowSnapshot.init)
        let journalRoot = FileManager.default.temporaryDirectory.appendingPathComponent("library-delete-\(UUID())")
        defer { try? FileManager.default.removeItem(at: journalRoot) }
        let journal = RecordingDeletionJournal(root: journalRoot)
        let cloud = CloudRecordingSyncCoordinator(transport: OfflinePhoneCloudTransport(), deletionJournal: journal)
        let state = LibraryViewState()
        let scene = try await NativeAlertTestScene.connected()
        let window = UIWindow(windowScene: scene), previous = scene.keyWindow
        let host = UIHostingController(rootView: LibraryView(state: state).modelContainer(db)
            .environment(cloud).environment(RecordingEngine()).environment(ProcessingCoordinator()))
        defer {
            state.deletion = nil; host.dismiss(animated: false)
            window.isHidden = true; previous?.makeKeyAndVisible()
        }
        window.rootViewController = host; window.makeKeyAndVisible()
        try await settle()
        let nativeList = try XCTUnwrap(collection(in: host.view))
        XCTAssertEqual(itemCount(nativeList), 3)

        state.requestDeletion(rows[0])
        _ = try await readyAlert(host)
        XCTAssertEqual(itemCount(nativeList), 3, "Pedir confirmação não remove a célula")
        // O harness não toca o botão físico: reproduz também o dismiss que
        // UIKit executa automaticamente ao acionar Cancelar/Excluir no alerta.
        try await dismissAlert(host)
        state.deletion = nil
        try await settle()
        XCTAssertNil(host.presentedViewController)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Recording>()), 3)
        XCTAssertEqual(itemCount(nativeList), 3)

        for (index, row) in rows.enumerated() {
            state.requestDeletion(row)
            try await dismissAlert(host)
            await state.confirmDeletion(row.id, cloud: cloud, context: context, enabled: false)
            try await settle()
            host.view.layoutIfNeeded()
            XCTAssertEqual(try context.fetchCount(FetchDescriptor<Recording>()), 2 - index)
            XCTAssertEqual(itemCount(nativeList), 2 - index)
            XCTAssertTrue(collection(in: host.view) === nativeList, "Até a exclusão do último item mantém a List")
            XCTAssertNil(state.deletion)
            XCTAssertTrue(state.deletingIDs.isEmpty)
        }
        let entries = try await journal.entries()
        XCTAssertEqual(entries.count, 3)
        XCTAssertTrue(entries.allSatisfy { !$0.cloudAcknowledged })
    }

    func testDeletionArrivingWhileDetailIsOpenClearsUUIDNavigation() async throws {
        let db = try container(), context = db.mainContext
        let target = try fixture(context, title: "Aberta")
        let id = target.id
        _ = try fixture(context, title: "Preservada")
        let journalRoot = FileManager.default.temporaryDirectory.appendingPathComponent("library-remote-delete-\(UUID())")
        defer { try? FileManager.default.removeItem(at: journalRoot) }
        let cloud = CloudRecordingSyncCoordinator(transport: OfflinePhoneCloudTransport(), deletionJournal: RecordingDeletionJournal(root: journalRoot))
        let state = LibraryViewState()
        let scene = try await NativeAlertTestScene.connected()
        let window = UIWindow(windowScene: scene), previous = scene.keyWindow
        defer { window.isHidden = true; previous?.makeKeyAndVisible() }
        let host = UIHostingController(rootView: LibraryView(state: state).modelContainer(db)
            .environment(cloud).environment(RecordingEngine()).environment(ProcessingCoordinator()))
        window.rootViewController = host; window.makeKeyAndVisible()
        try await settle()
        state.path = [id]
        try await settle()
        // Aciona a via de sync, fora da confirmação local da tela: a observação
        // deve retirar o destino assim que ele deixa de estar disponível.
        try await cloud.deleteRecording(id: id, in: context, enabled: false)
        try await settle()
        XCTAssertTrue(state.path.isEmpty)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Recording>()), 1)
        XCTAssertEqual(itemCount(try XCTUnwrap(collection(in: host.view))), 1)
    }

    private func itemCount(_ list: UICollectionView) -> Int {
        (0..<list.numberOfSections).reduce(0) { $0 + list.numberOfItems(inSection: $1) }
    }
}
