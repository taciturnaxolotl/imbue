import AVKit
import AetherEngine
import PlayerKit
import ServerKit
import SwiftUI

struct PlayerChrome: View {
    @Environment(AppModel.self) private var model
    @ObservedObject var engine: AetherEngine
    @Binding var speed: Float
    let visible: Bool
    let poke: () -> Void
    let holdOpen: () -> Void
    let close: () -> Void

    var body: some View {
        ZStack {
            if busy { ProgressView().controlSize(.large).tint(.white) }
            VStack {
                if visible { topBar }
                Spacer()
                #if os(iOS)
                if visible { transport }
                Spacer()
                #endif
                SkipSegmentButton().frame(maxWidth: .infinity, alignment: .trailing)
                if visible { Timeline(engine: engine, clock: engine.clock, poke: poke) }
            }
            .padding()
            .background {
                if visible {
                    LinearGradient(colors: [.black.opacity(0.6), .clear, .clear, .black.opacity(0.7)], startPoint: .top, endPoint: .bottom)
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                }
            }
        }
        .foregroundStyle(.white)
        .animation(.easeInOut(duration: 0.2), value: visible)
    }

    /// Until the first frame the spinner covers the wait for the server as well as the engine's load.
    private var busy: Bool {
        switch engine.playbackPhase {
        case .loading, .seeking, .rebuffering, .stalled: true
        default: !engine.hasFirstFrameReadyForDisplay
        }
    }

    private var topBar: some View {
        let item = model.player.item
        return HStack(alignment: .top) {
            #if os(iOS)
            Button(action: close) { Image(systemName: "xmark").font(.title2.bold()).padding(8) }
            #endif
            VStack(alignment: .leading) {
                Text(item?.seriesName ?? item?.name ?? "").font(.headline)
                if item?.seriesName != nil, let item {
                    Text(item.episodeTitle ?? item.name)
                        .font(.subheadline).foregroundStyle(.white.opacity(0.8))
                }
            }
            Spacer()
            HStack(spacing: 20) {
                PlayerMenus(player: model.player, speed: $speed, opened: holdOpen)
                #if os(iOS)
                PictureInPictureButton()
                AirPlayButton().frame(width: 30, height: 30)
                #endif
            }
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
                Text(formatClock(position, padsHours: false))
                Spacer()
                Text("-" + formatClock(duration - position, padsHours: false))
            }
            .font(.caption.monospacedDigit())
        }
    }
}

#if os(iOS)
/// The system's AirPlay picker; on the AVPlayer routes the receiver takes the stream, on the software route only the sound.
private struct AirPlayButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.prioritizesVideoDevices = true
        picker.tintColor = .white
        return picker
    }

    func updateUIView(_ picker: AVRoutePickerView, context: Context) {}
}
#endif
