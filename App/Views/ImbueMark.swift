import SwiftUI

/// The app icon, drawn from its own layers so the login header matches the home screen icon.
struct ImbueMark: View {
    var size: CGFloat = 88

    /// Bottom to top, with the icon's dark-appearance fills and opacities.
    private static let layers: [(name: String, color: Color, opacity: Double)] = [
        ("mark-0", Color(.displayP3, red: 0.149, green: 0.206, blue: 0.461), 1),
        ("mark-1", Color(.displayP3, red: 0.231, green: 0.311, blue: 0.741), 0.55),
        ("mark-2", Color(.displayP3, red: 0.324, green: 0.416, blue: 0.849), 0.75),
        ("mark-3", Color(.displayP3, red: 0.448, green: 0.542, blue: 0.914), 0.9),
        ("mark-4", .imbueAccent, 1),
    ]

    var body: some View {
        ZStack {
            Color.imbueIconBackground
            ForEach(Self.layers, id: \.name) { layer in
                Image(layer.name).resizable().renderingMode(.template)
                    .foregroundStyle(layer.color.opacity(layer.opacity))
            }
        }
        .frame(width: size, height: size)
        .clipShape(.rect(cornerRadius: size * 0.225, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: size * 0.225, style: .continuous).strokeBorder(.white.opacity(0.08)) }
    }
}
