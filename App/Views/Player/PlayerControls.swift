#if os(iOS)
import AetherEngine
import PlayerKit
import SwiftUI

/// Close and Picture in Picture leading, AirPlay trailing, each on glass.
struct TopControls: View {
    @Environment(PictureInPicture.self) private var pip
    let close: () -> Void

    var body: some View {
        HStack {
            HStack(spacing: PlayerMetrics.clusterSpacing) {
                Button(action: close) { ChromeIcon("xmark") }
                    .chromeHover()
                    .accessibilityLabel("Close")
                Button(action: pip.toggle) { ChromeIcon("pip.enter") }
                    .chromeHover()
                    .disabled(!pip.isAvailable)
                    .accessibilityLabel("Picture in Picture")
            }
            .chromeGlass(in: .capsule)
            Spacer()
            AirPlayButton()
                .frame(width: PlayerMetrics.bar.diameter, height: PlayerMetrics.bar.diameter)
                .chromeHover()
                .chromeGlass(in: .circle)
        }
        .buttonStyle(.plain)
    }
}

/// Skip back, play/pause and skip forward, centred on the picture.
struct Transport: View {
    @ObservedObject var engine: AetherEngine
    let player: Player
    let poke: () -> Void

    var body: some View {
        HStack(spacing: PlayerMetrics.transportSpacing) {
            control("gobackward.10", size: PlayerMetrics.skip) { player.skip(by: -10) }
                .accessibilityLabel("Back 10 seconds")
            control(engine.state == .playing ? "pause.fill" : "play.fill", size: PlayerMetrics.play) { engine.togglePlayPause() }
                .accessibilityLabel(engine.state == .playing ? "Pause" : "Play")
            control("goforward.30", size: PlayerMetrics.skip) { player.skip(by: 30) }
                .accessibilityLabel("Forward 30 seconds")
        }
        .buttonStyle(.plain)
    }

    private func control(_ symbol: String, size: PlayerMetrics.Control, action: @escaping () -> Void) -> some View {
        Button { action(); poke() } label: { ChromeIcon(symbol, size: size) }
            .chromeHover()
            .chromeGlass(in: .circle)
    }
}
#endif
