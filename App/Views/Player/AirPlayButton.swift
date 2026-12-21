#if os(iOS)
import AVKit
import SwiftUI

/// The system's AirPlay picker drawn with the same SF Symbol and vertical alignment as the other chrome icons,
/// with the invisible `AVRoutePickerView` underneath handling the tap and presenting the system route sheet.
struct AirPlayButton: View {
    var body: some View {
        ZStack {
            RoutePickerRepresentable()
                .opacity(0.02)
            ChromeIcon("airplayvideo")
                .allowsHitTesting(false)
        }
        .frame(width: PlayerMetrics.bar.diameter, height: PlayerMetrics.bar.diameter)
        .accessibilityLabel("AirPlay")
    }
}

private struct RoutePickerRepresentable: UIViewRepresentable {
    func makeUIView(context: Context) -> RoutePicker { RoutePicker() }
    func updateUIView(_ picker: RoutePicker, context: Context) {}
}

/// Fills its frame so the whole circle opens the system picker, without its own pointer highlight.
final class RoutePicker: AVRoutePickerView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        prioritizesVideoDevices = true
        tintColor = .clear
        backgroundColor = .clear
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layoutSubviews() {
        super.layoutSubviews()
        for button in Self.buttons(in: self) {
            if button.superview === self { button.frame = bounds }
            button.isPointerInteractionEnabled = false
        }
    }

    private static func buttons(in view: UIView) -> [UIButton] {
        view.subviews.flatMap { ($0 as? UIButton).map { [$0] } ?? buttons(in: $0) }
    }
}
#endif
