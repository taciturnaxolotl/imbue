import ServerKit
import SwiftUI

/// The icon's dark-appearance palette: blue washes over a near-black.
extension Color {
    static let imbueAccent = Color(.displayP3, red: 0.636, green: 0.718, blue: 0.96)
    static let imbueInk = Color(.displayP3, red: 0.121, green: 0.182, blue: 0.434)
    static let imbueCream = Color(.displayP3, red: 0.936, green: 0.915, blue: 0.864)
    static let imbueIconBackground = Color(.displayP3, red: 0.068, green: 0.101, blue: 0.23)
    static let imbueBackground = Color(.displayP3, red: 0.05, green: 0.046, blue: 0.06)
    static let imbueSecondary = Color(white: 0.6)
    static let imbueFill = Color(.displayP3, red: 0.12, green: 0.115, blue: 0.14)
}

extension View {
    /// The deep navy, blue-tinted look every browse screen shares.
    func imbueScreen() -> some View {
        background(Color.imbueBackground.ignoresSafeArea())
            .preferredColorScheme(.dark)
            .tint(.imbueAccent)
    }

    func cardButtonStyle() -> some View {
        #if os(tvOS)
        buttonStyle(.borderless)
        #else
        buttonStyle(.plain)
        #endif
    }

    /// The focus lift on artwork; tvOS only, where focus moves card to card.
    func cardHover() -> some View {
        #if os(tvOS)
        hoverEffect(.highlight)
        #else
        self
        #endif
    }
}

private struct ClientKey: EnvironmentKey {
    static var defaultValue: JellyfinClient { preconditionFailure("Read \\.client outside the signed-in tabs") }
}

extension EnvironmentValues {
    /// The signed-in client, set once by `RootTabs` so browse screens never handle a signed-out state.
    var client: JellyfinClient {
        get { self[ClientKey.self] }
        set { self[ClientKey.self] = newValue }
    }
}
