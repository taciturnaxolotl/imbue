import AetherEngine
import PlayerKit
import ServerKit
import SwiftUI

/// The only part of the chrome that follows the ~10 Hz clock, so the rest doesn't re-render with it.
/// Until the first frame is up the bar shows where playback will start, and a scrub there moves that start.
struct Timeline: View {
    @Environment(AppModel.self) private var model
    @ObservedObject var engine: AetherEngine
    @ObservedObject var clock: PlaybackClock
    let poke: () -> Void
    let holdOpen: () -> Void
    @State private var scrubbed: Double?
    /// A released drag's target, shown until the engine lands there so the bar doesn't snap back.
    @State private var seeking: Double?

    var body: some View {
        // 0 while nobody knows it, which leaves the bar empty and nothing to scrub over.
        let duration = max(engine.duration, model.player.item?.runtime ?? 0)
        let fraction = { (time: Double) in duration > 0 ? time / duration : 0 }
        let position = scrubbed.map { $0 * duration } ?? seeking ?? model.player.position
        let buffered = engine.hasFirstFrameReadyForDisplay ? max(clock.bufferedPosition, position) : 0
        VStack(spacing: 6) {
            ScrubBar(value: fraction(position), buffered: fraction(buffered), scrubbed: $scrubbed, released: {
                if duration > 0 { seek(to: $0 * duration) }
            })
            .allowsHitTesting(duration > 0)
            ScrubTimes(position: position, duration: duration).foregroundStyle(.white.opacity(0.7))
        }
        // A finger holding still sends nothing, so the controls wait for it to lift.
        .onChange(of: scrubbed == nil) { _, released in released ? poke() : holdOpen() }
        .accessibilityElement()
        .accessibilityLabel("Position")
        .accessibilityValue(spoken(position) + (duration > 0 ? " of " + spoken(duration) : ""))
        .accessibilityAdjustableAction { model.player.skip(by: $0 == .increment ? 10 : -10); poke() }
    }

    private func spoken(_ time: Double) -> String {
        Duration.seconds(time.isFinite ? time : 0).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide))
    }

    private func seek(to target: Double) {
        seeking = target
        Task {
            await model.player.seek(to: target)
            if seeking == target { seeking = nil }
        }
    }
}
