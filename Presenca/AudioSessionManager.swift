import AVFAudio
import Foundation

@MainActor
final class AudioSessionManager {
    func activateForRecording() throws {
        // Em versões recentes do sistema a entrada pode permanecer silenciada
        // no escopo do app depois de uma mudança de rota. Sempre a reativamos
        // antes de abrir o motor de captura, para não gerar CAFs zerados.
        try AVAudioApplication.shared.setInputMuted(false)
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(
            .playAndRecord,
            mode: .measurement,
            options: [.defaultToSpeaker]
        )
        try session.setActive(true)
        // Reuniões presenciais devem usar o microfone do iPhone. Sem essa
        // escolha explícita, uma rota Bluetooth previamente conectada pode ser
        // selecionada pelo sistema e entregar amostras silenciosas.
        if let builtInMicrophone = session.availableInputs?.first(where: { $0.portType == .builtInMic }) {
            try session.setPreferredInput(builtInMicrophone)
        }
    }

    func deactivateAfterRecording() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
