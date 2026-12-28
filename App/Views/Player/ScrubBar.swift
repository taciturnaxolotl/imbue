import ServerKit
import SwiftUI

/// A thin capsule filled to `value`, in fractions of its width. A drag moves it by how far the finger travels,
/// wherever it starts, and thickens it meanwhile.
struct ScrubBar: View {
    let value: Double
    var buffered = 0.0
    /// Where the finger has it; nil when nobody is dragging.
    @Binding var scrubbed: Double?
    var hitHeight = PlayerMetrics.trackHitHeight
    var moved: (Double) -> Void = { _ in }
    var released: (Double) -> Void = { _ in }

    #if os(iOS)
    @State private var start: Double?
    @State private var width: CGFloat = 1
    @GestureState private var touching = false
    #endif

    var body: some View {
        track
            .frame(height: hitHeight)
            .contentShape(.rect)
            #if os(iOS)
            .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = max($0, 1) }
            .gesture(scrubbing)
            // A drag the system takes over is never released, only cancelled.
            .onChange(of: touching) { if !touching { reset() } }
            #endif
            .animation(.spring(duration: 0.25), value: scrubbed == nil)
    }

    private var track: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Rectangle().fill(.white.opacity(0.25))
                Rectangle().fill(.white.opacity(0.35)).frame(width: geometry.size.width * Self.clamped(buffered))
                Rectangle().fill(.white).frame(width: geometry.size.width * Self.clamped(scrubbed ?? value))
            }
        }
        .frame(height: scrubbed == nil ? PlayerMetrics.trackHeight : PlayerMetrics.scrubbingTrackHeight)
        .clipShape(.capsule)
    }

    #if os(iOS)
    private var scrubbing: some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($touching) { _, touching, _ in touching = true }
            .onChanged { change in
                let from = start ?? value
                let target = Self.clamped(from + change.translation.width / width)
                start = from
                scrubbed = target
                moved(target)
            }
            .onEnded { _ in
                if let scrubbed, scrubbed != start { released(scrubbed) }
                reset()
            }
    }

    private func reset() {
        start = nil
        scrubbed = nil
    }
    #endif

    private static func clamped(_ fraction: Double) -> Double { min(max(fraction, 0), 1) }
}

/// Time played and time left, under a scrub bar; only the first when the duration isn't known.
struct ScrubTimes: View {
    let position: Double
    let duration: Double

    var body: some View {
        HStack {
            Text(formatClock(position, padsHours: false))
            Spacer()
            if duration > 0 { Text("-" + formatClock(max(0, duration - position), padsHours: false)) }
        }
        .font(.caption.monospacedDigit().weight(.medium))
    }
}
