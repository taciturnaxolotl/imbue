import AetherEngine
import PlayerKit
import SwiftUI

/// The controls over the picture: they fade in and out together over a soft scrim, while the spinner and the
/// skip-segment offer stay up on their own.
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
            Scrim().opacity(visible ? 1 : 0)
            if engine.isBusy { ProgressView().controlSize(.large) }
            #if os(iOS)
            Transport(engine: engine, player: model.player, poke: poke).shown(visible && !engine.isBusy)
            #endif
            VStack(spacing: PlayerMetrics.edge) {
                #if os(iOS)
                TopControls(opened: holdOpen, poke: poke, close: close).shown(visible)
                #endif
                Spacer()
                SubtitlesLoading(engine: engine)
                SkipSegmentButton().frame(maxWidth: .infinity, alignment: .trailing)
                bottomBar.shown(visible)
            }
            .padding(PlayerMetrics.edge)
        }
        .foregroundStyle(.white)
        .tint(.white)
        .environment(\.colorScheme, .dark)
        .animation(.easeInOut(duration: 0.25), value: visible)
    }

    private var bottomBar: some View {
        VStack(spacing: 8) {
            HStack(alignment: .bottom) {
                title
                Spacer()
                PlayerMenus(player: model.player, speed: $speed, opened: holdOpen)
            }
            Timeline(engine: engine, clock: engine.clock, poke: poke, holdOpen: holdOpen)
        }
    }

    private var title: some View {
        let item = model.player.item
        return VStack(alignment: .leading, spacing: 2) {
            Text(item?.seriesName ?? item?.name ?? "").font(.headline.bold())
            if item?.seriesName != nil, let item {
                Text(item.episodeTitle ?? item.name).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .lineLimit(1)
    }
}

extension AetherEngine {
    /// A spinner is up. Until the first frame it covers the wait for the server as well as the engine's load.
    var isBusy: Bool {
        switch playbackPhase {
        case .loading, .seeking, .rebuffering, .stalled: true
        default: !hasFirstFrameReadyForDisplay
        }
    }
}

/// Says a picked track is on its way: the server can take minutes to pull one out of a big file the first time.
/// Quiet while a spinner is up, which already says to wait.
struct SubtitlesLoading: View {
    @ObservedObject var engine: AetherEngine

    var body: some View {
        if engine.isLoadingSubtitles, !engine.isBusy {
            Label("Loading subtitles…", systemImage: "captions.bubble")
                .font(.subheadline)
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.8), radius: 3)
                .allowsHitTesting(false)
        }
    }
}

private extension View {
    /// Fades rather than removes, so a menu open on a control isn't torn down when the controls hide.
    func shown(_ visible: Bool) -> some View {
        opacity(visible ? 1 : 0).allowsHitTesting(visible).accessibilityHidden(!visible)
    }
}

/// Darkens just the top and bottom edges, enough for white controls to read over a bright picture.
private struct Scrim: View {
    var body: some View {
        VStack {
            LinearGradient(colors: [.black.opacity(0.45), .clear], startPoint: .top, endPoint: .bottom)
                .frame(height: PlayerMetrics.topScrim)
            Spacer()
            LinearGradient(colors: [.clear, .black.opacity(0.6)], startPoint: .top, endPoint: .bottom)
                .frame(height: PlayerMetrics.bottomScrim)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}
