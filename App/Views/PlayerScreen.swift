import AetherEngine
import PlayerKit
import ServerKit
import SwiftUI

struct PlayerScreen: View {
    @Environment(AppModel.self) private var model
    @State private var controlsVisible = true
    @State private var hideTask: Task<Void, Never>?

    var body: some View {
        let engine = model.player.engine
        ZStack {
            Color.black.ignoresSafeArea()
            AetherPlayerSurface(engine: engine).ignoresSafeArea()
            SubtitleOverlay(engine: engine, settings: model.settings).ignoresSafeArea()
            if model.settings.showsDiagnostics {
                Diagnostics(engine: engine).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            PlayerChrome(engine: engine, clock: engine.clock, visible: controlsVisible, poke: poke)
        }
        .persistentSystemOverlays(.hidden)
        #if os(iOS)
        .statusBarHidden(!controlsVisible)
        .onTapGesture { controlsVisible ? hide() : poke() }
        #else
        .onPlayPauseCommand { engine.togglePlayPause(); poke() }
        .onMoveCommand { direction in
            switch direction {
            case .left: skip(-10)
            case .right: skip(30)
            default: poke()
            }
        }
        .onExitCommand { controlsVisible ? hide() : model.player.stop() }
        #endif
        .onAppear(perform: poke)
    }

    /// Shows the controls and hides them again after a few idle seconds.
    private func poke() {
        controlsVisible = true
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, model.player.engine.state == .playing else { return }
            hide()
        }
    }

    private func hide() {
        hideTask?.cancel()
        withAnimation { controlsVisible = false }
    }

    private func skip(_ seconds: Double) {
        let engine = model.player.engine
        Task { await engine.seek(to: max(0, engine.clock.currentTime + seconds)) }
        poke()
    }
}

private struct PlayerChrome: View {
    @Environment(AppModel.self) private var model
    @ObservedObject var engine: AetherEngine
    @ObservedObject var clock: PlaybackClock
    let visible: Bool
    let poke: () -> Void
    @State private var scrub: Double?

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
                    timeline
                }
                .padding()
                .background { LinearGradient(colors: [.black.opacity(0.6), .clear, .clear, .black.opacity(0.7)], startPoint: .top, endPoint: .bottom).ignoresSafeArea() }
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

    private var title: (String, String?) {
        guard let item = model.player.plan?.item else { return ("", nil) }
        return item.seriesName.map { ($0, [item.episodeLabel, item.name].compactMap { $0 }.joined(separator: " · ")) } ?? (item.name, nil)
    }

    private var topBar: some View {
        HStack(alignment: .top) {
            #if os(iOS)
            Button { model.player.stop() } label: { Image(systemName: "xmark").font(.title2.bold()).padding(8) }
            #endif
            VStack(alignment: .leading) {
                Text(title.0).font(.headline)
                if let subtitle = title.1 { Text(subtitle).font(.subheadline).foregroundStyle(.white.opacity(0.8)) }
            }
            Spacer()
            TrackMenus(player: model.player, poke: poke)
        }
    }

    #if os(iOS)
    private var transport: some View {
        HStack(spacing: 48) {
            Button { seek(by: -10) } label: { Image(systemName: "gobackward.10") }
            Button { engine.togglePlayPause(); poke() } label: {
                Image(systemName: engine.state == .playing ? "pause.fill" : "play.fill").font(.system(size: 44))
            }
            Button { seek(by: 30) } label: { Image(systemName: "goforward.30") }
        }
        .font(.system(size: 30))
        .opacity(busy ? 0 : 1)
    }
    #endif

    private var timeline: some View {
        VStack(spacing: 4) {
            #if os(iOS)
            Slider(value: Binding(get: { scrub ?? clock.currentTime }, set: { scrub = $0; poke() }),
                   in: 0...max(engine.duration, 1)) { editing in
                guard !editing, let target = scrub else { return }
                Task { await engine.seek(to: target); scrub = nil }
            }
            #else
            ProgressView(value: min(clock.currentTime, engine.duration), total: max(engine.duration, 1))
            #endif
            HStack {
                Text(formatTime(scrub ?? clock.currentTime))
                Spacer()
                Text("-" + formatTime(max(0, engine.duration - (scrub ?? clock.currentTime))))
            }
            .font(.caption.monospacedDigit())
        }
    }

    private func seek(by seconds: Double) {
        Task { await engine.seek(to: max(0, clock.currentTime + seconds)) }
        poke()
    }
}

private struct TrackMenus: View {
    let player: Player
    let poke: () -> Void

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
            }
        }
        .onTapGesture(perform: poke)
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
