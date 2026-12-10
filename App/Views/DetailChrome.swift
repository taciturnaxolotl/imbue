import ServerKit
import SwiftUI

extension View {
    /// A bare inline bar, so the header art runs up under it; a TV has no bar to dress.
    func detailBarStyle() -> some View {
        #if os(tvOS)
        self
        #else
        navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
        #endif
    }

    /// The bar's material and compact title fading in as the header scrolls away, and the actions menu.
    func detailChrome(title: String, barOpacity: Double, actions: [DetailAction], webURL: URL?) -> some View {
        modifier(DetailChrome(title: title, barOpacity: barOpacity, actions: actions, webURL: webURL))
    }
}

private struct DetailChrome: ViewModifier {
    @Environment(\.openURL) private var openURL
    let title: String
    let barOpacity: Double
    let actions: [DetailAction]
    let webURL: URL?

    func body(content: Content) -> some View {
        #if os(tvOS)
        content.hidingSystemScrollEdge()
        #else
        content
            .hidingSystemScrollEdge()
            .overlay(alignment: .top) {
                VStack(spacing: 0) {
                    Color.clear.frame(height: 0)
                    Divider().opacity(0.5)
                }
                .background(.ultraThinMaterial, ignoresSafeAreaEdges: .top)
                .opacity(barOpacity)
                .allowsHitTesting(false)
            }
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.imbueSecondary)
                        .lineLimit(1)
                        .opacity(barOpacity)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        ForEach(actions) { Button($0.title, systemImage: $0.menuSymbol, action: $0.perform) }
                        if let webURL {
                            Button("Open in Jellyfin", systemImage: "safari") { openURL(webURL) }
                        }
                    } label: {
                        Image(systemName: "ellipsis").foregroundStyle(.white)
                    }
                }
            }
        #endif
    }
}

private extension View {
    /// The art supplies its own top shading, so the system's automatic blur under the bar would only muddy it.
    @ViewBuilder func hidingSystemScrollEdge() -> some View {
        if #available(iOS 26, tvOS 26, *) {
            scrollEdgeEffectHidden(true, for: .top)
        } else {
            self
        }
    }
}
