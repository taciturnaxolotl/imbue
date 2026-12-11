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

/// Refreshes every screen, first asking whether the server answers. A spinner stands in while it works, and a
/// warning shows for a few seconds when the server couldn't be reached.
struct RefreshButton: View {
    @Environment(AppModel.self) private var model
    @State private var phase = Phase.idle

    private enum Phase { case idle, working, failed }

    var body: some View {
        Group {
            if phase == .working {
                ProgressView().accessibilityLabel("Refreshing")
            } else {
                Button(action: refresh) {
                    Label(phase == .failed ? "Couldn't Reach Server" : "Refresh",
                          systemImage: phase == .failed ? "exclamationmark.arrow.circlepath" : "arrow.clockwise")
                        .foregroundStyle(phase == .failed ? Color.orange : Color.primary)
                }
            }
        }
        .sensoryFeedback(trigger: phase) { old, new in
            switch (old, new) {
            case (_, .working): .impact(weight: .light)
            case (_, .failed): .error
            case (.working, .idle): .success
            default: nil
            }
        }
    }

    private func refresh() {
        phase = .working
        Task {
            async let floor: Void = Task.sleep(for: .seconds(0.6))
            await model.connectivity.check()
            if !model.isOffline { model.refresh() }
            try? await floor
            phase = model.isOffline ? .failed : .idle
            guard phase == .failed else { return }
            try? await Task.sleep(for: .seconds(2.5))
            if phase == .failed { phase = .idle }
        }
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
