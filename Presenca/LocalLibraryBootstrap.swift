import Foundation
import Observation
import SwiftData
import SwiftUI
import UIKit

/// Abre a biblioteca persistente somente quando a proteção de dados do iPhone
/// permite seu acesso. Uma execução de `BGTask` antes do primeiro desbloqueio
/// após um reboot não pode derrubar o app nem criar uma biblioteca vazia.
@MainActor
@Observable
final class LocalLibraryBootstrap {
    enum State: Equatable {
        case ready
        case awaitingDeviceUnlock
        case unavailable
    }

    private(set) var modelContainer: ModelContainer?
    private(set) var state: State = .awaitingDeviceUnlock
    private(set) var unavailableMessage: String?
    private(set) var revision = 0
    private var backgroundProcessingConfigured = false

    private let protectedDataAvailable: @MainActor () -> Bool
    private let persistentFactory: @MainActor () throws -> ModelContainer

    init(protectedDataAvailable: @escaping @MainActor () -> Bool = { UIApplication.shared.isProtectedDataAvailable },
         persistentFactory: (@MainActor () throws -> ModelContainer)? = nil) {
        self.protectedDataAvailable = protectedDataAvailable
        self.persistentFactory = persistentFactory ?? { try Self.makePersistentContainer() }
        // Nenhum container temporário é necessário para a tela de erro ou
        // desbloqueio. Falha de schema também pode ser recuperada sem trap.
        refreshPersistentStore()
    }

    var isReady: Bool { state == .ready && modelContainer != nil }

    func refreshPersistentStore() {
        guard state != .ready else { return }
        guard protectedDataAvailable() else {
            state = .awaitingDeviceUnlock
            unavailableMessage = nil
            return
        }

        do {
            modelContainer = try persistentFactory()
            state = .ready
            unavailableMessage = nil
            revision &+= 1
        } catch {
            // Não existe motivo seguro para encerrar o processo: o usuário
            // pode desbloquear o aparelho, liberar espaço ou reabrir o app.
            // Enquanto isso a interface não expõe a biblioteca temporária.
            state = .unavailable
            unavailableMessage = error.localizedDescription
        }
    }

    func configureBackgroundProcessing(coordinator: ProcessingCoordinator) {
        guard isReady, let modelContainer, !AppRuntime.isRunningTests else { return }
        if let exportsRoot = try? MeetingExportMaintenance.defaultExportsRoot() {
            _ = MeetingExportMaintenance.cleanupExpiredCopies(in: exportsRoot)
        }
        if !backgroundProcessingConfigured {
            TranscriptionTemporaryFileCleanup.cleanupOrphans()
            TranscriptionBackgroundTaskManager.shared.registerAutomaticHandler()
            backgroundProcessingConfigured = true
        }
        TranscriptionBackgroundTaskManager.shared.configure(
            modelContainer: modelContainer,
            coordinator: coordinator
        )
    }

    private static func makePersistentContainer() throws -> ModelContainer {
        // A biblioteca atual ainda usa constraints locais (`.unique`) e
        // relacionamentos que não são compatíveis com a sincronização
        // automática do SwiftData/CloudKit. Mesmo após habilitarmos o
        // container iCloud para transferir reuniões e áudio, este índice fica
        // explicitamente local até a migração de schema ser feita.
        //
        // O sync integral é implementado por uma camada CloudKit própria,
        // que transfere um envelope versionado e os artefatos imutáveis de
        // áudio. Assim, um caminho do sandbox de um iPhone nunca vira uma
        // referência usada pelo Mac.
        let configuration = ModelConfiguration(cloudKitDatabase: .none)
        return try ModelContainer(
            for: Recording.self,
            AudioAsset.self,
            Transcript.self,
            TranscriptSegment.self,
            Speaker.self,
            MeetingAnalysis.self,
            AnalysisItem.self,
            ProcessingJob.self,
            ProcessingResult.self,
            configurations: configuration
        )
    }


}

struct PrometheusRootView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(LocalLibraryBootstrap.self) private var library
    @Environment(ProcessingCoordinator.self) private var processing

    var body: some View {
        Group {
            if library.isReady, let container = library.modelContainer {
                LocalLibraryContextScope(container: container) { ContentView() }
                    .id(library.revision)
            } else {
                VStack(spacing: 18) {
                    ContentUnavailableView(
                        library.state == .awaitingDeviceUnlock
                            ? "Biblioteca protegida"
                            : "Biblioteca local indisponível",
                        systemImage: "lock.shield",
                        description: Text(unavailableDescription)
                    )

                    Button("Tentar novamente") {
                        library.refreshPersistentStore()
                        library.configureBackgroundProcessing(coordinator: processing)
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding()
            }
        }
        .task {
            refreshIfPossible()
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            refreshIfPossible()
        }
        .onReceive(NotificationCenter.default.publisher(
            for: UIApplication.protectedDataDidBecomeAvailableNotification
        )) { _ in
            refreshIfPossible()
        }
    }

    private var unavailableDescription: String {
        switch library.state {
        case .awaitingDeviceUnlock:
            "Desbloqueie o iPhone uma vez após reiniciá-lo. O Prometheus abrirá sua biblioteca local sem criar uma cópia vazia."
        case .unavailable:
            library.unavailableMessage ?? "Tente novamente em alguns instantes. Nenhum áudio será alterado."
        case .ready:
            ""
        }
    }

    private func refreshIfPossible() {
        library.refreshPersistentStore()
        library.configureBackgroundProcessing(coordinator: processing)
    }
}

/// O proprietário acompanha toda a subárvore e suas tarefas. Não transporta
/// um ModelContext sozinho de uma Scene temporária para a biblioteca final.
struct LocalLibraryContextScope<Content: View>: View {
    let container: ModelContainer
    @ViewBuilder var content: () -> Content
    var body: some View {
        content()
            .modelContainer(container)
            .environment(\.modelContext, container.mainContext)
    }
}
