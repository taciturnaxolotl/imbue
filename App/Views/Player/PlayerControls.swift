#if os(iOS)
import AetherEngine
import PlayerKit
import ServerKit
import SwiftUI

/// Laid out as Apple's player: close on its own, then Picture in Picture, AirPlay and Send to TV together, volume trailing.
struct TopControls: View {
    @Environment(PictureInPicture.self) private var pip
    let opened: () -> Void
    let poke: () -> Void
    let close: () -> Void

    var body: some View {
        HStack(spacing: PlayerMetrics.groupSpacing) {
            Button(action: close) { ChromeIcon("xmark") }
                .chromeHover()
                .chromeGlass(in: .circle)
                .accessibilityLabel("Close")
            HStack(spacing: PlayerMetrics.clusterSpacing) {
                Button(action: pip.toggle) { ChromeIcon("pip.enter") }
                    .chromeHover()
                    .disabled(!pip.isAvailable)
                    .accessibilityLabel("Picture in Picture")
                AirPlayButton()
                    .chromeHover()
                SendToTVButton(opened: opened)
            }
            .chromeGlass(in: .capsule)
            Spacer(minLength: 0)
            VolumeControl(poke: poke)
        }
        .buttonStyle(.plain)
        .modifier(RemoteErrorAlert(covers: true))
    }
}

/// Hands what's playing to another device on its server, where it left off here; nothing when there is none.
/// It plays on here until the server has taken it, so a failed send costs nothing.
private struct SendToTVButton: View {
    @Environment(AppModel.self) private var model
    let opened: () -> Void
    @State private var sending = false

    var body: some View {
        let remote = model.remote
        if let item = model.player.item, !remote.sessions.isEmpty, remote.isOnActiveServer(item) {
            Menu {
                Section("Send to") {
                    ForEach(remote.sessions) { session in
                        Button(session.displayName, systemImage: "tv") {
                            Task { await send(item, to: session) }
                        }
                    }
                }
            } label: {
                ChromeIcon("tv")
            }
            .chromeHover()
            .disabled(sending)
            .accessibilityLabel("Send to TV")
            .simultaneousGesture(TapGesture().onEnded(opened))
        }
    }

    private func send(_ item: Item, to session: RemoteSession) async {
        sending = true
        defer { sending = false }
        guard await model.remote.handOff(item, at: model.player.position, to: session) else { return }
        model.remote.selectTarget(session)
        // Something else may have started meanwhile.
        if model.player.item?.id == item.id { model.stopPlayback() }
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
