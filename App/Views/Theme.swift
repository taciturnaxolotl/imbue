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
            .imbueTint()
    }

    /// iOS only: tvOS fills every resting button with the tint, and its labels with it too.
    func imbueTint() -> some View {
        #if os(tvOS)
        self
        #else
        tint(.imbueAccent)
        #endif
    }

    /// A tab's root title; tvOS pins it behind the scrolling content, and its tab bar already names the screen.
    func tabTitle(_ title: String) -> some View {
        #if os(tvOS)
        self
        #else
        navigationTitle(title)
        #endif
    }

    /// A pushed screen's title: the navigation title on iOS. tvOS pins that behind the scrolling content and
    /// clips toolbar items beside it, so there the screen puts a `PageHeader` in its content instead.
    func pageTitle(_ title: String) -> some View {
        tabTitle(title)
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

/// A pushed screen's title and controls at the top of its content, scrolling with it. tvOS only; see `pageTitle`.
struct PageHeader<Controls: View>: View {
    let title: String
    @ViewBuilder var controls: Controls

    var body: some View {
        #if os(tvOS)
        if !title.isEmpty {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.title2.bold()).lineLimit(1)
                Spacer()
                controls
            }
            .padding(.horizontal, Metrics.screenPadding)
        }
        #endif
    }
}

extension PageHeader where Controls == EmptyView {
    init(_ title: String) { self.init(title: title) { EmptyView() } }
}
