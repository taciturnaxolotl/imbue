import AetherEngine
import PlayerKit
import ServerKit
import SwiftUI

/// The only part of the chrome that follows the ~10 Hz clock, so the rest doesn't re-render with it.
/// Until the first frame is up the clock hasn't reached the start position, so the bar holds it and ignores touches.
struct Timeline: View {
    @Environment(AppModel.self) private var model
    @ObservedObject var engine: AetherEngine
    @ObservedObject var clock: PlaybackClock
    let poke: () -> Void
    @State private var drag: (start: Double, target: Double)?
    /// A released drag's target, shown until the engine lands there so the bar doesn't snap back.
    @State private var seeking: Double?
    @State private var width: CGFloat = 1

    var body: some View {
        let ready = engine.hasFirstFrameReadyForDisplay
        let duration = max(engine.duration, model.player.plan?.item.runtime ?? 0, 1)
        let position = drag?.target ?? seeking ?? (ready ? clock.currentTime : model.player.plan?.startPosition ?? 0)
        let buffered = ready ? max(clock.bufferedPosition, position) : 0
        VStack(spacing: 6) {
            Track(played: position / duration, buffered: buffered / duration, thick: drag != nil)
                .frame(height: PlayerMetrics.trackHitHeight)
                .contentShape(.rect)
                #if os(iOS)
                .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = max($0, 1) }
                .gesture(scrubbing(from: position, duration: duration), isEnabled: ready)
                #endif
            HStack {
                Text(formatClock(position, padsHours: false))
                Spacer()
                Text("-" + formatClock(duration - position, padsHours: false))
            }
            .font(.caption.monospacedDigit().weight(.medium))
            .foregroundStyle(.white.opacity(0.7))
        }
        .animation(.spring(duration: 0.25), value: drag == nil)
    }

    #if os(iOS)
    /// A drag moves the playhead by how far it travels along the bar, wherever it starts; the seek waits for the release.
    private func scrubbing(from position: Double, duration: Double) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { change in
                let start = drag?.start ?? position
                drag = (start, min(max(start + change.translation.width / width * duration, 0), duration))
                poke()
            }
            .onEnded { _ in
                defer { drag = nil }
                guard let drag, drag.target != drag.start else { return }
                seeking = drag.target
                Task {
                    await engine.seek(to: drag.target)
                    if seeking == drag.target { seeking = nil }
                }
            }
    }
    #endif
}

/// A thin capsule: played in white over what's buffered over the rest; it thickens while dragged.
private struct Track: View {
    let played: Double
    let buffered: Double
    let thick: Bool

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Rectangle().fill(.white.opacity(0.25))
                Rectangle().fill(.white.opacity(0.35)).frame(width: geometry.size.width * Self.clamped(buffered))
                Rectangle().fill(.white).frame(width: geometry.size.width * Self.clamped(played))
            }
        }
        .frame(height: thick ? PlayerMetrics.scrubbingTrackHeight : PlayerMetrics.trackHeight)
        .clipShape(.capsule)
    }

    private static func clamped(_ fraction: Double) -> Double { min(max(fraction, 0), 1) }
}
