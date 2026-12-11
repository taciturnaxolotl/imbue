import SwiftUI

extension View {
    /// The Offline pill over a browse screen while the server is out of reach.
    func offlineBanner() -> some View {
        modifier(OfflineBanner())
    }
}

private struct OfflineBanner: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .top) {
                if model.isOffline { OfflinePill().padding(.bottom, 8).transition(.move(edge: .top).combined(with: .opacity)) }
            }
            .animation(.easeOut(duration: 0.25), value: model.isOffline)
    }
}

/// "Offline", with a Retry that asks the server again.
private struct OfflinePill: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 12) {
            Label("Offline", systemImage: "wifi.slash")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
            Button { Task { await model.connectivity.check() } } label: {
                Text("Retry")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.imbueAccent)
                    .opacity(model.connectivity.isChecking ? 0 : 1)
                    .overlay { if model.connectivity.isChecking { ProgressView() } }
            }
            .buttonStyle(.plain)
            .disabled(model.connectivity.isChecking)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color.imbueFill, in: .capsule)
        .overlay { Capsule().strokeBorder(Color.imbueAccent.opacity(0.35)) }
    }
}
