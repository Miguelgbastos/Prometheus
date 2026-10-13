import Foundation

enum RecordingError: LocalizedError {
    case couldNotStart
    case insufficientStorage(requiredBytes: Int64)
    case couldNotCreateRecoveryJournal

    var errorDescription: String? {
        switch self {
        case .couldNotStart: "Não foi possível iniciar a gravação."
        case .insufficientStorage: "Não há espaço livre suficiente para iniciar uma gravação com segurança."
        case .couldNotCreateRecoveryJournal: "Não foi possível preparar a recuperação segura da gravação."
        }
    }
}

enum RecordingStoragePolicy {
    nonisolated static let minimumAvailableBytes: Int64 = 250 * 1_024 * 1_024

    nonisolated static func canStart(availableBytes: Int64) -> Bool {
        availableBytes >= minimumAvailableBytes
    }
}
