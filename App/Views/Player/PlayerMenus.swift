import PlayerKit
import ServerKit
import SwiftUI

/// Audio, subtitles and speed, each its own button; audio and subtitles only when there is a choice.
/// Track picks go through the player, which renegotiates a transcode when it has to.
struct PlayerMenus: View {
    let player: Player
    @Binding var speed: Float
    let opened: () -> Void
    private static let rates: [Float] = [0.5, 0.75, 1, 1.25, 1.5, 2]

    var body: some View {
        let audio = player.plan?.mediaSource.streams(.audio) ?? []
        let subtitles = player.plan?.subtitles ?? []
        HStack(spacing: PlayerMetrics.clusterSpacing) {
            if audio.count > 1 {
                menu("waveform", label: "Audio") {
                    Picker("Audio", selection: Binding(get: { player.audioStream }, set: { $0.map(player.select(audio:)) })) {
                        ForEach(audio) { Text($0.label).tag(Optional($0)) }
                    }
                    .pickerStyle(.inline)
                }
            }
            if !subtitles.isEmpty {
                menu(player.subtitleStream == nil ? "captions.bubble" : "captions.bubble.fill", label: "Subtitles") {
                    Picker("Subtitles", selection: Binding(get: { player.subtitleStream }, set: { player.select(subtitle: $0) })) {
                        Text("Off").tag(MediaStream?.none)
                        ForEach(subtitles) { Text($0.label).tag(Optional($0)) }
                    }
                    .pickerStyle(.inline)
                }
            }
            menu("gauge.with.dots.needle.67percent", label: "Playback Speed") {
                Picker("Playback Speed", selection: Binding(get: { speed }, set: { speed = $0; player.engine.setRate($0) })) {
                    ForEach(Self.rates.filter { $0 <= player.engine.maxSupportedRate }, id: \.self) { rate in
                        Text(rate.formatted() + "×").tag(rate)
                    }
                }
                .pickerStyle(.inline)
            }
        }
        #if os(iOS)
        .chromeGlass(in: .capsule)
        #endif
    }

    private func menu(_ symbol: String, label: String, @ViewBuilder content: () -> some View) -> some View {
        // Opening by pointer doesn't always deliver the tap, so the menu's content reports the open too.
        Menu { content().onAppear(perform: opened) } label: { ChromeIcon(symbol) }
            .chromeHover()
            .accessibilityLabel(label)
            .simultaneousGesture(TapGesture().onEnded(opened))
    }
}
