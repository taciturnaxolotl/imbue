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

/// Refreshes every screen online; offline it asks whether the server is back, which reloads them if so.
struct RefreshButton: View {
    @Environment(AppModel.self) private var model
    @State private var spins = 0

    var body: some View {
        Button("Refresh", systemImage: "arrow.clockwise") {
            spins += 1
            if model.isOffline { Task { await model.connectivity.check() } } else { model.refresh() }
        }
        .symbolEffect(.rotate, value: spins)
        .disabled(model.connectivity.isChecking)
    }
}

extension View {
    /// Greys out and disables something that needs the server while offline, so screens keep their layout.
    func offlineDimmed(_ item: Item) -> some View {
        modifier(OfflineDimmed(item: item, available: nil))
    }

    func offlineDimmed(available: Bool) -> some View {
        modifier(OfflineDimmed(item: nil, available: available))
    }
}

private struct OfflineDimmed: ViewModifier {
    @Environment(AppModel.self) private var model
    let item: Item?
    let available: Bool?

    func body(content: Content) -> some View {
        let usable = !model.isOffline || (available ?? item.map(model.offline.has) ?? true)
        content
            .opacity(usable ? 1 : 0.35)
            .saturation(usable ? 1 : 0)
            .disabled(!usable)
            .animation(.easeOut(duration: 0.2), value: usable)
    }
}
