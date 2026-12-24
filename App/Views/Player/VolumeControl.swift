#if os(iOS)
import AVFAudio
import MediaPlayer
import SwiftUI

/// The device's volume: a bar to drag and a speaker that mutes, on glass.
struct VolumeControl: View {
    let poke: () -> Void
    @State private var level = Double(AVAudioSession.sharedInstance().outputVolume)
    @State private var scrubbed: Double?
    /// Where unmuting goes back to.
    @State private var unmuted = 0.3
    @State private var system = SystemVolume()

    private static let levels = AVAudioSession.sharedInstance().publisher(for: \.outputVolume).receive(on: DispatchQueue.main)

    var body: some View {
        let shown = scrubbed ?? level
        HStack(spacing: 4) {
            ScrubBar(value: level, scrubbed: $scrubbed, hitHeight: PlayerMetrics.bar.diameter, moved: set)
                .frame(maxWidth: PlayerMetrics.volumeWidth)
                .accessibilityElement()
                .accessibilityLabel("Volume")
                .accessibilityValue(shown.formatted(.percent.precision(.fractionLength(0))))
                .accessibilityAdjustableAction { set(level + ($0 == .increment ? 0.1 : -0.1)) }
            Button(action: toggleMute) {
                ChromeIcon("speaker.wave.3.fill", value: shown)
            }
            .chromeHover()
            .accessibilityLabel(shown == 0 ? "Unmute" : "Mute")
        }
        .padding(.leading, 16)
        .background { SystemVolumeView(system: system).opacity(0.02).allowsHitTesting(false).accessibilityHidden(true) }
        .chromeGlass(in: .capsule)
        .onReceive(Self.levels) { heard in
            // The echo of our own change would cut its animation short.
            guard scrubbed == nil, abs(Double(heard) - level) > 0.01 else { return }
            withAnimation(Self.glide) { level = Double(heard) }
        }
    }

    private static let glide = Animation.smooth(duration: 0.25)

    private func toggleMute() {
        if level > 0 { unmuted = level }
        withAnimation(Self.glide) { set(level > 0 ? 0 : unmuted) }
    }

    private func set(_ target: Double) {
        level = min(max(target, 0), 1)
        system.slider?.value = Float(level)
        poke()
    }
}

/// The slider inside the system's volume view, the only way an app can set the device's volume.
@MainActor
private final class SystemVolume {
    weak var slider: UISlider?
}

private struct SystemVolumeView: UIViewRepresentable {
    let system: SystemVolume

    func makeUIView(context: Context) -> MPVolumeView {
        let view = MPVolumeView()
        system.slider = view.subviews.lazy.compactMap { $0 as? UISlider }.first
        return view
    }

    func updateUIView(_ view: MPVolumeView, context: Context) {}
}
#endif
