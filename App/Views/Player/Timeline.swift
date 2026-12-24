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
    @State private var scrubbed: Double?
    /// A released drag's target, shown until the engine lands there so the bar doesn't snap back.
    @State private var seeking: Double?

    var body: some View {
        let duration = max(engine.duration, model.player.item?.runtime ?? 0, 1)
        let position = scrubbed.map { $0 * duration } ?? seeking ?? model.player.position
        let buffered = engine.hasFirstFrameReadyForDisplay ? max(clock.bufferedPosition, position) : 0
        VStack(spacing: 6) {
            ScrubBar(value: position / duration, buffered: buffered / duration, scrubbed: $scrubbed) { _ in
                poke()
            } released: {
                seek(to: $0 * duration)
            }
            ScrubTimes(position: position, duration: duration).foregroundStyle(.white.opacity(0.7))
        }
    }

    private func seek(to target: Double) {
        seeking = target
        Task {
            await model.player.seek(to: target)
            if seeking == target { seeking = nil }
        }
    }
}
