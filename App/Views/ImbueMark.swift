import SwiftUI

/// The app icon's four washes, drawn live so the login header matches the home screen icon.
struct ImbueMark: View {
    var size: CGFloat = 88

    private static let washes: [(path: [CGFloat], color: Color, opacity: Double)] = [
        ([46, 40, 30, 72, 60, 112, 46, 150, 32, 182, 56, 220, 40], Color(.displayP3, red: 0.315, green: 0.405, blue: 0.737), 0.28),
        ([84, 38, 70, 74, 98, 112, 84, 152, 70, 184, 94, 220, 80], Color(.displayP3, red: 0.271, green: 0.365, blue: 0.769), 0.5),
        ([122, 40, 108, 76, 134, 114, 122, 150, 110, 186, 130, 220, 118], Color(.displayP3, red: 0.336, green: 0.432, blue: 0.82), 0.85),
        ([160, 40, 148, 76, 172, 114, 160, 150, 148, 186, 166, 220, 156], .imbueAccent, 1),
    ]

    var body: some View {
        ZStack {
            Color.imbueIconBackground
            ForEach(Self.washes.indices, id: \.self) { index in
                Wave(points: Self.washes[index].path)
                    .fill(Self.washes[index].color.opacity(Self.washes[index].opacity))
            }
        }
        .frame(width: size, height: size)
        .clipShape(.rect(cornerRadius: size * 0.225, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: size * 0.225, style: .continuous).strokeBorder(.white.opacity(0.08)) }
    }

    /// `M0 y0 C c1 c2 p1 C c3 c4 p2 L220 220 L0 220 Z` in the icon's 220-unit artboard.
    private struct Wave: Shape {
        let points: [CGFloat]

        func path(in rect: CGRect) -> Path {
            let s = rect.width / 220
            let p = { (x: CGFloat, y: CGFloat) in CGPoint(x: x * s, y: y * s) }
            var path = Path()
            path.move(to: p(0, points[0]))
            path.addCurve(to: p(112, points[6]), control1: p(points[1], points[2]), control2: p(points[3], points[4]))
            path.addCurve(to: p(220, points[12]), control1: p(points[7], points[8]), control2: p(points[9], points[10]))
            path.addLine(to: p(220, 220))
            path.addLine(to: p(0, 220))
            path.closeSubpath()
            return path
        }
    }
}
