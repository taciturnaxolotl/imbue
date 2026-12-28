import AetherEngine
import SwiftUI

/// Shows playback. iOS always uses our own player, since AVKit there can't host our menus and buttons;
/// tvOS keeps Apple's player wherever AVPlayer carries the video and ours on the software route.
struct PlayerHost: View {
    @Environment(AppModel.self) private var model
    @ObservedObject var engine: AetherEngine
    @Environment(\.playerZoom) private var zoom
    /// The viewer's speed for this item, put back after each load since a load returns the engine to 1x.
    @State private var speed: Float = 1
    #if os(iOS)
    @State private var pip = PictureInPicture()
    #else
    /// The last real route was the software one. A reload passes through no route at all, which must not swap the players.
    @State private var software = false
    #endif

    var body: some View {
        presenter
            .onChange(of: model.player.item?.id) {
                speed = 1
                #if os(iOS)
                pip.stop()
                #endif
            }
            .onChange(of: engine.hasFirstFrameReadyForDisplay) { _, ready in
                if ready, speed != 1 { engine.setRate(speed) }
            }
    }

    #if os(iOS)
    private var presenter: some View {
        Color.clear
            .fullScreenCover(isPresented: Binding(get: { model.player.isActive && !pip.hidesPlayer },
                                                  set: { if !$0 { close() } })) {
                CustomPlayer(speed: $speed, close: close)
                    .environment(model)
                    .environment(pip)
                    .zoomingOut(of: model.playSource, in: zoom)
            }
            .onAppear { pip.attach(to: engine) }
            .onChange(of: pip.isActive) { _, active in
                // The window was closed from itself while the player screen was away.
                if !active, pip.hidesPlayer {
                    pip.hidesPlayer = false
                    model.stopPlayback()
                }
            }
    }

    /// Closing the screen under a PiP window only puts the screen away; playback goes on in the window.
    private func close() {
        if pip.isActive { pip.hidesPlayer = true } else { model.stopPlayback() }
    }
    #else
    private var presenter: some View {
        let playing = model.player.isActive
        return SystemPlayer(engine: engine, isActive: playing && !software, speed: $speed) { model.stopPlayback() }
            .frame(width: 0, height: 0)
            .onChange(of: engine.videoRoute) { _, route in
                if route != .none { software = route == .software }
            }
            .onChange(of: playing) { if !playing { software = false } }
            .fullScreenCover(isPresented: Binding(get: { playing && software },
                                                  set: { if !$0 { model.stopPlayback() } })) {
                CustomPlayer(speed: $speed, close: model.stopPlayback).environment(model)
            }
    }
    #endif
}

#if os(iOS)
private extension View {
    /// The system zoom: out of the tapped source and back into it, with its own interactive pull to close.
    @ViewBuilder func zoomingOut(of source: String?, in namespace: Namespace.ID?) -> some View {
        if let source, let namespace { navigationTransition(.zoom(sourceID: source, in: namespace)) } else { self }
    }
}
#endif
