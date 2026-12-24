import AetherEngine
import PlayerKit
import SwiftUI

/// Our own player screen: the engine's surface, our subtitles and our chrome, on whichever route plays.
struct CustomPlayer: View {
    @Environment(AppModel.self) private var model
    @Binding var speed: Float
    let close: () -> Void
    @State private var controlsVisible = true
    @State private var hideTask: Task<Void, Never>?
    #if os(iOS)
    @Environment(PictureInPicture.self) private var pip
    #else
    @FocusState private var videoFocused: Bool
    #endif

    var body: some View {
        let engine = model.player.engine
        #if os(iOS)
        screen(engine)
            .statusBarHidden()
            .onAppear(perform: pip.playerShown)
            .onAppear(perform: poke)
        #else
        screen(engine)
            .onExitCommand { controlsVisible ? hide() : close() }
            .onAppear(perform: poke)
        #endif
    }

    private func screen(_ engine: AetherEngine) -> some View {
        ZStack {
            Color.black.ignoresSafeArea()
            AetherPlayerSurface(engine: engine).ignoresSafeArea()
            SubtitleOverlay(engine: engine, settings: model.settings).ignoresSafeArea()
            if model.settings.showsDiagnostics {
                Diagnostics(engine: engine).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            #if os(iOS)
            // On an AVPlayerLayer iOS draws its own.
            if pip.isActive, engine.videoRoute == .software { PictureInPicturePlaceholder() }
            touchTarget
            PlayerChrome(engine: engine, speed: $speed, visible: controlsVisible, poke: poke, holdOpen: holdOpen, close: close)
            #else
            remoteTarget
            PlayerChrome(engine: engine, speed: $speed, visible: controlsVisible, poke: poke, holdOpen: holdOpen, close: close)
            #endif
        }
        .persistentSystemOverlays(controlsVisible ? .automatic : .hidden)
    }

    #if os(iOS)
    /// Tap toggles the controls, a double tap on either half skips, a pinch fills or fits. Pulling down to close is the zoom transition's.
    private var touchTarget: some View {
        HStack(spacing: 0) {
            tapZone(skip: -10)
            tapZone(skip: 30)
        }
        .ignoresSafeArea()
        .simultaneousGesture(MagnifyGesture().onEnded {
            model.player.engine.videoGravity = $0.magnification > 1 ? .resizeAspectFill : .resizeAspect
        })
    }

    private func tapZone(skip seconds: Double) -> some View {
        Color.clear
            .contentShape(.rect)
            .onTapGesture(count: 2) { model.player.skip(by: seconds); poke() }
            .onTapGesture { controlsVisible ? hide() : poke() }
    }
    #else
    /// Holds focus while the controls are hidden, so the remote's swipes and clicks always land somewhere.
    /// Play/pause is left to the engine's remote command handling.
    private var remoteTarget: some View {
        Color.clear
            .focusable(!controlsVisible)
            .focused($videoFocused)
            .onMoveCommand { direction in
                switch direction {
                case .left: model.player.skip(by: -10)
                case .right: model.player.skip(by: 30)
                default: poke()
                }
            }
            .onTapGesture(perform: poke)
            .onChange(of: controlsVisible) { _, visible in videoFocused = !visible }
    }
    #endif

    /// Shows the controls and hides them again after a few idle seconds of playback.
    private func poke() {
        controlsVisible = true
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, model.player.engine.state == .playing else { return }
            hide()
        }
    }

    /// Keeps the controls up (a menu is open) until the viewer taps the picture.
    private func holdOpen() {
        controlsVisible = true
        hideTask?.cancel()
    }

    private func hide() {
        hideTask?.cancel()
        withAnimation { controlsVisible = false }
    }
}

#if os(iOS)
/// Where the picture was, while it plays in the window, as in Apple's player.
private struct PictureInPicturePlaceholder: View {
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "pip").font(.system(size: 44, weight: .light))
            Text("Playing in Picture in Picture").font(.subheadline)
        }
        .foregroundStyle(.white.opacity(0.5))
        .allowsHitTesting(false)
    }
}
#endif
