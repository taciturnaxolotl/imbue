import AetherEngine
import PlayerKit
import ServerKit
import SwiftUI

/// Apple's player screen wherever AVPlayer carries the video; our own chrome on the software route.
struct PlayerScreen: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        RouteSwitch(engine: model.player.engine)
            .onAppear { EngineLog.emit("[imbue] player cover on screen", category: .engine) }
    }
}

private struct RouteSwitch: View {
    @Environment(AppModel.self) private var model
    @ObservedObject var engine: AetherEngine

    var body: some View {
        if engine.videoRoute == .software {
            CustomPlayer()
        } else {
            // Clear underneath, so swiping AVKit's screen away reveals home rather than an empty cover,
            // which then goes without an animation of its own.
            SystemPlayer(engine: engine) {
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { model.stopPlayback() }
            }
            .presentationBackground(.clear)
        }
    }
}

/// Our own chrome, for the software route, where there is no AVPlayer for AVKit to show.
private struct CustomPlayer: View {
    @Environment(AppModel.self) private var model
    @State private var controlsVisible = true
    @State private var hideTask: Task<Void, Never>?
    #if os(tvOS)
    @FocusState private var videoFocused: Bool
    #endif

    var body: some View {
        let engine = model.player.engine
        ZStack {
            Color.black.ignoresSafeArea()
            AetherPlayerSurface(engine: engine).ignoresSafeArea()
            SubtitleOverlay(engine: engine, settings: model.settings).ignoresSafeArea()
            if model.settings.showsDiagnostics {
                Diagnostics(engine: engine).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            #if os(tvOS)
            remoteTarget
            #endif
            PlayerChrome(engine: engine, visible: controlsVisible, poke: poke, holdOpen: holdOpen)
        }
        .persistentSystemOverlays(.hidden)
        #if os(iOS)
        .statusBarHidden(!controlsVisible)
        .onTapGesture { controlsVisible ? hide() : poke() }
        #else
        .onExitCommand { controlsVisible ? hide() : model.stopPlayback() }
        #endif
        .onAppear(perform: poke)
    }

    #if os(tvOS)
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

private struct PlayerChrome: View {
    @Environment(AppModel.self) private var model
    @ObservedObject var engine: AetherEngine
    let visible: Bool
    let poke: () -> Void
    let holdOpen: () -> Void

    var body: some View {
        ZStack {
            if busy { ProgressView().controlSize(.large).tint(.white) }
            if case .error(let message) = engine.playbackPhase {
                ContentUnavailableView("Playback failed", systemImage: "exclamationmark.triangle", description: Text(message))
            }
            if visible {
                VStack {
                    topBar
                    Spacer()
                    #if os(iOS)
                    transport
                    Spacer()
                    #endif
                    Timeline(engine: engine, clock: engine.clock, poke: poke)
                }
                .padding()
                .background {
                    LinearGradient(colors: [.black.opacity(0.6), .clear, .clear, .black.opacity(0.7)], startPoint: .top, endPoint: .bottom)
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                }
                .transition(.opacity)
            }
        }
        .foregroundStyle(.white)
        .animation(.easeInOut(duration: 0.2), value: visible)
    }

    private var busy: Bool {
        switch engine.playbackPhase {
        case .loading, .seeking, .rebuffering, .stalled: true
        default: false
        }
    }

    private var topBar: some View {
        let item = model.player.plan?.item
        return HStack(alignment: .top) {
            #if os(iOS)
            Button { model.stopPlayback() } label: { Image(systemName: "xmark").font(.title2.bold()).padding(8) }
            #endif
            VStack(alignment: .leading) {
                Text(item?.seriesName ?? item?.name ?? "").font(.headline)
                if item?.seriesName != nil, let item {
                    Text([item.episodeLabel, item.name].compactMap { $0 }.joined(separator: " · "))
                        .font(.subheadline).foregroundStyle(.white.opacity(0.8))
                }
            }
            Spacer()
            TrackMenus(player: model.player, opened: holdOpen)
        }
    }

    #if os(iOS)
    private var transport: some View {
        HStack(spacing: 48) {
            Button { model.player.skip(by: -10); poke() } label: { Image(systemName: "gobackward.10") }
            Button { engine.togglePlayPause(); poke() } label: {
                Image(systemName: engine.state == .playing ? "pause.fill" : "play.fill").font(.system(size: 44))
            }
            Button { model.player.skip(by: 30); poke() } label: { Image(systemName: "goforward.30") }
        }
        .font(.system(size: 30))
        .opacity(busy ? 0 : 1)
    }
    #endif
}

/// The only part of the chrome that follows the ~10 Hz clock, so the rest doesn't re-render with it.
/// Until the first frame is up the clock hasn't reached the start position, so the bar holds it and ignores touches.
private struct Timeline: View {
    @Environment(AppModel.self) private var model
    @ObservedObject var engine: AetherEngine
    @ObservedObject var clock: PlaybackClock
    let poke: () -> Void
    @State private var scrub: Double?

    var body: some View {
        let ready = engine.hasFirstFrameReadyForDisplay
        let duration = max(engine.duration, model.player.plan?.item.runtime ?? 0, 1)
        let position = scrub ?? (ready ? clock.currentTime : model.player.plan?.startPosition ?? 0)
        VStack(spacing: 4) {
            #if os(iOS)
            Slider(value: Binding(get: { position }, set: { scrub = $0; poke() }), in: 0...duration) { editing in
                guard !editing, let target = scrub else { return }
                Task { await engine.seek(to: target); scrub = nil }
            }
            .disabled(!ready)
            #else
            ProgressView(value: min(position, duration), total: duration)
            #endif
            HStack {
                Text(formatTime(position))
                Spacer()
                Text("-" + formatTime(max(0, duration - position)))
            }
            .font(.caption.monospacedDigit())
        }
    }
}

private struct TrackMenus: View {
    let player: Player
    let opened: () -> Void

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
            if let subtitles = source?.streams(.subtitle), !subtitles.isEmpty {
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
        }
    }
}

private struct Diagnostics: View {
    @ObservedObject var engine: AetherEngine
    @ObservedObject var diagnostics: EngineDiagnostics

    init(engine: AetherEngine) {
        self.engine = engine
        diagnostics = engine.diagnostics
    }

    var body: some View {
        let t = diagnostics.liveTelemetry
        let mbps = { (value: Double?) in value.map { String(format: "%.1f", $0) } ?? "-" }
        let lines = [
            "route     \(engine.videoRoute.rawValue)",
            "video     \(engine.sourceVideoCodecName ?? "-") \(engine.sourceVideoWidth)x\(engine.sourceVideoHeight) → \(String(describing: engine.videoFormat))",
            "dv        \(engine.sourceDVProfile.map { "profile \($0)" } ?? "-")",
            "decoder   \(engine.activeVideoDecoder ?? "-")",
            "audio     \(engine.audioDelivery.rawValue) · \(engine.activeAudioDecoder ?? "-")",
            "container \(engine.sourceContainerFormat ?? "-")",
            "media     \(mbps(t?.instantBitrateMbps)) Mb/s (avg \(mbps(t?.averageBitrateMbps)))",
            "network   \(mbps(t?.networkThroughputMbps)) Mb/s",
            "buffer    \(t?.forwardBufferSeconds.map { String(format: "%.0f s", $0) } ?? "-") · dropped \(t?.droppedFrameCount.map(String.init) ?? "-")",
        ]
        Text(lines.joined(separator: "\n"))
            .font(.caption2.monospaced())
            .foregroundStyle(.green)
            .padding(8)
            .background(.black.opacity(0.6), in: .rect(cornerRadius: 6))
            .padding(.top, 60).padding(.leading)
            .allowsHitTesting(false)
    }
}
