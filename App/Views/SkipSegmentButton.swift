import SwiftUI

/// Offers to skip the intro, credits or other marked part under the playhead, when the viewer chose to be asked.
/// Place it bottom-trailing over the video; it takes no space while there is nothing to skip.
struct SkipSegmentButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let segment = model.settings.segmentSkipping == .ask ? model.player.skippableSegment : nil
        ZStack {
            if let segment {
                Button { model.skip(segment) } label: {
                    Label(model.skipTitle(for: segment), systemImage: "forward.end.fill")
                        .font(.headline)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 12)
                        .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .chromeHover(Capsule())
                .chromeGlass(in: .capsule)
                .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .bottomTrailing)))
            }
        }
        .animation(.easeInOut(duration: 0.25), value: segment?.id)
    }
}
