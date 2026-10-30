import AVFoundation
import Foundation
import Observation

/// Reprodutor deliberadamente restrito à cópia local baixada pelo usuário.
/// O Mac não pede áudio ao iCloud de forma implícita e nunca toca no original
/// preservado no iPhone.
@MainActor
@Observable
final class MacAudioPlaybackController: NSObject {
    enum State: Equatable {
        case idle
        case playing
        case paused
        case failed(String)
    }

    private(set) var state: State = .idle
    private(set) var elapsed: TimeInterval = 0
    private(set) var duration: TimeInterval = 0

    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var sourceURL: URL?

    func toggle(url: URL) {
        if sourceURL == url, state == .playing {
            pause()
            return
        }
        play(url: url)
    }

    func play(url: URL) {
        do {
            try prepareIfNeeded(url: url)
            guard let player else { return }
            guard player.play() else { throw CocoaError(.fileReadUnknown) }
            updateElapsed()
            state = .playing
            startTimer()
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    /// Reproduz uma evidência a partir do timestamp no áudio local que a
    /// pessoa escolheu baixar. Nunca dispara um download implícito do iCloud.
    func play(from offset: TimeInterval, url: URL) {
        do {
            try prepareIfNeeded(url: url)
            guard let player else { return }
            player.currentTime = offset.isFinite ? min(max(0, offset), player.duration) : 0
            guard player.play() else { throw CocoaError(.fileReadUnknown) }
            updateElapsed()
            state = .playing
            startTimer()
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    func pause() {
        player?.pause()
        state = .paused
        stopTimer()
        updateElapsed()
    }

    func stop() {
        player?.stop()
        player?.currentTime = 0
        player = nil
        sourceURL = nil
        elapsed = 0
        duration = 0
        state = .idle
        stopTimer()
    }

    func seek(to value: TimeInterval, url: URL) {
        do {
            try prepareIfNeeded(url: url)
            guard let player else { return }
            player.currentTime = value.isFinite ? min(max(0, value), player.duration) : 0
            updateElapsed()
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    func skip(by interval: TimeInterval, url: URL) {
        seek(to: elapsed + interval, url: url)
    }

    private func prepareIfNeeded(url: URL) throws {
        guard sourceURL != url || player == nil else { return }
        stop()
        let newPlayer = try AVAudioPlayer(contentsOf: url)
        newPlayer.delegate = self
        newPlayer.prepareToPlay()
        player = newPlayer
        sourceURL = url
        duration = newPlayer.duration
        elapsed = 0
    }

    private func startTimer() {
        stopTimer()
        timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.updateElapsed()
            }
        }
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func updateElapsed() {
        guard let player else { return }
        elapsed = player.currentTime
        duration = player.duration
    }
}

extension MacAudioPlaybackController: AVAudioPlayerDelegate {
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let finishedPlayerID = ObjectIdentifier(player)
        Task { @MainActor [weak self] in
            guard let self, let activePlayer = self.player,
                  ObjectIdentifier(activePlayer) == finishedPlayerID else { return }
            stopTimer()
            elapsed = duration
            state = flag ? .paused : .failed("A reprodução foi interrompida.")
        }
    }
}
