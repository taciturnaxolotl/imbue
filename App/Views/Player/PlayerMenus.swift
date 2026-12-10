import PlayerKit
import ServerKit
import SwiftUI

/// Audio, subtitle and speed pickers. Track picks go through the player, which renegotiates a transcode when it has to.
struct PlayerMenus: View {
    let player: Player
    @Binding var speed: Float
    let opened: () -> Void
    private static let rates: [Float] = [0.5, 0.75, 1, 1.25, 1.5, 2]

    var body: some View {
        let source = player.plan?.mediaSource
        HStack(spacing: 20) {
            if let audio = source?.streams(.audio), audio.count > 1 {
                Menu {
                    Picker("Audio", selection: Binding(get: { player.audioStream }, set: { $0.map(player.select(audio:)) })) {
                        ForEach(audio) { Text($0.label).tag(Optional($0)) }
                    }
                } label: {
                    Image(systemName: "waveform.circle").font(.title2)
                }
                .simultaneousGesture(TapGesture().onEnded(opened))
            }
            if let subtitles = player.plan?.subtitles, !subtitles.isEmpty {
                Menu {
                    Picker("Subtitles", selection: Binding(get: { player.subtitleStream }, set: { player.select(subtitle: $0) })) {
                        Text("Off").tag(MediaStream?.none)
                        ForEach(subtitles) { Text($0.label).tag(Optional($0)) }
                    }
                } label: {
                    Image(systemName: player.subtitleStream == nil ? "captions.bubble" : "captions.bubble.fill").font(.title2)
                }
                .simultaneousGesture(TapGesture().onEnded(opened))
            }
            Menu {
                Picker("Speed", selection: Binding(get: { speed }, set: { speed = $0; player.engine.setRate($0) })) {
                    ForEach(Self.rates.filter { $0 <= player.engine.maxSupportedRate }, id: \.self) { rate in
                        Text(rate.formatted() + "×").tag(rate)
                    }
                }
            } label: {
                Image(systemName: "gauge.with.dots.needle.67percent").font(.title2)
            }
            .simultaneousGesture(TapGesture().onEnded(opened))
        }
    }
}
