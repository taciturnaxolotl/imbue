#if os(iOS)
import AVKit
import SwiftUI

/// The system's AirPlay picker, drawn as one of our round controls; on the AVPlayer routes the receiver takes the stream, on the software route only the sound.
struct AirPlayButton: UIViewRepresentable {
    func makeUIView(context: Context) -> RoutePicker { RoutePicker() }
    func updateUIView(_ picker: RoutePicker, context: Context) {}
}

/// Fills its frame, so the whole circle opens the picker, and leaves the pointer to the SwiftUI circle around it
/// instead of its own square highlight.
final class RoutePicker: AVRoutePickerView {
    private static let glyph = UIImage.SymbolConfiguration(pointSize: PlayerMetrics.bar.glyph, weight: .semibold)

    override init(frame: CGRect) {
        super.init(frame: frame)
        prioritizesVideoDevices = true
        tintColor = .white
        backgroundColor = .clear
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layoutSubviews() {
        super.layoutSubviews()
        for button in Self.buttons(in: self) {
            if button.superview === self { button.frame = bounds }
            button.isPointerInteractionEnabled = false
            if button.preferredSymbolConfigurationForImage(in: .normal) != Self.glyph {
                button.setPreferredSymbolConfiguration(Self.glyph, forImageIn: .normal)
            }
        }
    }

    private static func buttons(in view: UIView) -> [UIButton] {
        view.subviews.flatMap { ($0 as? UIButton).map { [$0] } ?? buttons(in: $0) }
    }
}
#endif
