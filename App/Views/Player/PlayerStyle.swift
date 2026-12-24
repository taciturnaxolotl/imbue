import SwiftUI

/// The player chrome's sizes, so its look is tuned in one place.
enum PlayerMetrics {
    #if os(tvOS)
    static let edge: CGFloat = 40
    static let clusterSpacing: CGFloat = 20
    static let trackHeight: CGFloat = 10
    static let scrubbingTrackHeight: CGFloat = 10
    static let trackHitHeight: CGFloat = 10
    static let topScrim: CGFloat = 200
    static let bottomScrim: CGFloat = 400
    #else
    /// A round control: its hit and highlight circle, and the symbol drawn in it.
    struct Control {
        let diameter: CGFloat
        let glyph: CGFloat
    }

    static let bar = Control(diameter: 44, glyph: 17)
    static let skip = Control(diameter: 64, glyph: 26)
    static let play = Control(diameter: 80, glyph: 34)
    static let transportSpacing: CGFloat = 40
    static let edge: CGFloat = 16
    static let clusterSpacing: CGFloat = 0
    static let groupSpacing: CGFloat = 12
    static let volumeWidth: CGFloat = 134
    static let trackHeight: CGFloat = 5
    static let scrubbingTrackHeight: CGFloat = 12
    static let trackHitHeight: CGFloat = 32
    static let topScrim: CGFloat = 140
    static let bottomScrim: CGFloat = 220
    #endif
}

extension View {
    /// Liquid Glass where the system has it, a dark material before.
    @ViewBuilder
    func chromeGlass(in shape: some Shape) -> some View {
        if #available(iOS 26, tvOS 26, *) {
            glassEffect(.regular.interactive(), in: shape)
        } else {
            background(.ultraThinMaterial, in: shape)
        }
    }
}

#if os(iOS)
extension View {
    /// The pointer morphs into the control's own shape rather than a square around its frame.
    func chromeHover(_ shape: some Shape = Circle()) -> some View {
        contentShape(.hoverEffect, shape).hoverEffect(.highlight)
    }
}

/// A symbol centred in a round control's circle, all of which takes the tap.
struct ChromeIcon: View {
    let symbol: String
    let size: PlayerMetrics.Control
    /// How much of a variable symbol to fill, such as a speaker's waves.
    let value: Double?

    init(_ symbol: String, size: PlayerMetrics.Control = PlayerMetrics.bar, value: Double? = nil) {
        self.symbol = symbol
        self.size = size
        self.value = value
    }

    var body: some View {
        Image(systemName: symbol, variableValue: value)
            .font(.system(size: size.glyph, weight: .semibold))
            .contentTransition(value == nil ? .symbolEffect(.replace) : .identity)
            .frame(width: size.diameter, height: size.diameter)
            .contentShape(.circle)
    }
}
#else
extension View {
    /// Focus draws the platter on tvOS.
    func chromeHover(_ shape: some Shape = Circle()) -> some View { self }
}

struct ChromeIcon: View {
    let symbol: String

    init(_ symbol: String) {
        self.symbol = symbol
    }

    var body: some View {
        Image(systemName: symbol).font(.title2)
    }
}
#endif
