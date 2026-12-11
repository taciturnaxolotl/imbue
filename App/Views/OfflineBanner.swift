import ServerKit
import SwiftUI

extension View {
    /// Says "Offline" beside a refresh that asks the server again, in the toolbar on iOS and as a pill on tvOS.
    func offlineBanner() -> some View {
        modifier(OfflineBanner())
    }
}

private struct OfflineBanner: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        #if os(iOS)
        content.toolbar {
            if model.isOffline {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    OfflineLabel()
                    RefreshButton()
                }
            }
        }
        #else
        content
            .safeAreaInset(edge: .top) {
                if model.isOffline {
                    HStack(spacing: 12) { OfflineLabel(); RefreshButton() }
                        .padding(.horizontal, 16).padding(.vertical, 8)
                        .background(Color.imbueFill, in: .capsule)
                        .padding(.bottom, 8)
                }
            }
            .animation(.easeOut(duration: 0.25), value: model.isOffline)
        #endif
    }
}

/// "Offline" with its symbol, sized to sit among toolbar buttons.
struct OfflineLabel: View {
    var body: some View {
        Label("Offline", systemImage: "wifi.slash")
            .labelStyle(.titleAndIcon)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Color.imbueSecondary)
            .fixedSize()
            .padding(.leading, 8)
    }
}

/// Refreshes every screen online; offline it asks whether the server is back. Spins while it works, at least one turn.
struct RefreshButton: View {
    @Environment(AppModel.self) private var model
    @State private var spinning = false

    var body: some View {
        Button("Refresh", systemImage: "arrow.clockwise") {
            spinning = true
            Task {
                async let turn: Void = Task.sleep(for: .seconds(0.8))
                if model.isOffline { await model.connectivity.check() } else { model.refresh() }
                try? await turn
                spinning = false
            }
        }
        .symbolEffect(.rotate.clockwise, options: .repeat(.continuous), isActive: spinning || model.connectivity.isChecking)
        .disabled(spinning)
    }
}

extension View {
    /// Greys out, but leaves tappable, what isn't downloaded while offline, so screens keep their layout.
    func offlineDimmed(_ item: Item) -> some View {
        modifier(OfflineDimmed(item: item))
    }
}

private struct OfflineDimmed: ViewModifier {
    @Environment(AppModel.self) private var model
    let item: Item

    func body(content: Content) -> some View {
        let usable = !model.isOffline || model.offline.has(item)
        content
            .opacity(usable ? 1 : 0.45)
            .saturation(usable ? 1 : 0)
            .animation(.easeOut(duration: 0.2), value: usable)
    }
}
