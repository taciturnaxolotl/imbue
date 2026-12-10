import SwiftUI

extension EnvironmentValues {
    /// Shared by the play buttons and the player cover, so the player zooms out of what was tapped.
    @Entry var playerZoom: Namespace.ID?
}

extension View {
    /// Marks the view the player zooms out of, and back into on close, when playback starts from `id`.
    @ViewBuilder func playSource(_ id: String) -> some View {
        #if os(iOS)
        modifier(PlaySource(id: id))
        #else
        self
        #endif
    }
}

#if os(iOS)
private struct PlaySource: ViewModifier {
    @Environment(\.playerZoom) private var namespace
    let id: String

    func body(content: Content) -> some View {
        if let namespace { content.matchedTransitionSource(id: id, in: namespace) } else { content }
    }
}
#endif
