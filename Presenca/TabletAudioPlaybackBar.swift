import SwiftUI

struct TabletAudioPlaybackBar: View {
    @Bindable var playback: AudioPlaybackEngine
    let audio: AudioAssetDescriptor
    let duration: TimeInterval

    private var playing: Bool { if case .playing = playback.state { true } else { false } }
    private var safeDuration: Double { duration.isFinite ? max(1, duration) : 1 }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 20) { controls; timeline.frame(minWidth: 180) }
            VStack(spacing: 8) { timeline; HStack(spacing: 24) { controls } }
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
        .background(.bar)
        .accessibilityIdentifier("tablet.playbackBar")
    }

    private var controls: some View {
        Group {
            Button("Voltar 15 segundos", systemImage: "gobackward.15") {
                playback.skip(by: -15, audio: audio)
            }
            .labelStyle(.iconOnly).buttonStyle(.bordered).buttonBorderShape(.circle).controlSize(.large)
            Button { playback.toggle(audio: audio) } label: {
                Image(systemName: playing ? "pause.fill" : "play.fill")
                    .font(.title2).frame(minWidth: 32, minHeight: 32)
            }
            .buttonStyle(.borderedProminent).buttonBorderShape(.circle).controlSize(.extraLarge)
            .accessibilityLabel(playing ? "Pausar áudio" : "Reproduzir áudio")
            Button("Avançar 15 segundos", systemImage: "goforward.15") {
                playback.skip(by: 15, audio: audio)
            }
            .labelStyle(.iconOnly).buttonStyle(.bordered).buttonBorderShape(.circle).controlSize(.large)
        }
    }

    private var timeline: some View {
        VStack(spacing: 4) {
            Slider(value: Binding(get: { min(max(0, playback.elapsed), safeDuration) },
                set: { playback.seek(to: $0, audio: audio) }), in: 0...safeDuration) {
                Text("Posição da reprodução")
            }
            .accessibilityValue("\(timeString(playback.elapsed)) de \(timeString(duration))")
            HStack {
                Text(timeString(playback.elapsed))
                Spacer()
                Text("−\(timeString(max(0, duration - playback.elapsed)))")
            }.font(.caption).monospacedDigit().foregroundStyle(.secondary)
        }
    }
}
