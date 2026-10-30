import Foundation
import Observation
import SwiftData

/// As células e os caminhos de navegação não retêm modelos que podem ser
/// invalidados por uma exclusão local ou recebida do iCloud.
struct LibraryRowSnapshot: Identifiable, Equatable {
    let id: UUID
    let title: String
    let createdAt: Date
    let duration: TimeInterval

    init(_ recording: Recording) {
        id = recording.id
        title = recording.title
        createdAt = recording.createdAt
        duration = recording.duration
    }
}

@MainActor @Observable final class LibraryViewState {
    var path: [UUID] = []
    var deletion: RecordingDeletionPresentation?
    private(set) var deletingIDs = Set<UUID>()

    func requestDeletion(_ row: LibraryRowSnapshot) {
        guard !deletingIDs.contains(row.id) else { return }
        deletion = .confirmation(.init(id: row.id, title: row.title))
    }

    func retainNavigation(availableIDs: Set<UUID>) {
        path.removeAll { !availableIDs.contains($0) }
    }

    func confirmDeletion(_ id: UUID, cloud: CloudRecordingSyncCoordinator,
                         context: ModelContext, enabled: Bool) async {
        guard deletingIDs.insert(id).inserted else { return }
        defer { deletingIDs.remove(id) }
        deletion = nil
        path.removeAll { $0 == id }
        // A navegação e a confirmação são dispensadas antes de invalidar os
        // modelos. A exclusão durável continua sendo responsabilidade do sync.
        await Task.yield()
        do { try await cloud.deleteRecording(id: id, in: context, enabled: enabled) }
        catch { deletion = .failure(error.localizedDescription) }
    }
}
