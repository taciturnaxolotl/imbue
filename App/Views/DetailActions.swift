import ServerKit
import SwiftUI

/// Scales on focus (tvOS) and dips on press, for the detail page's custom buttons.
struct PressableButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Pressable(configuration: configuration)
    }

    private struct Pressable: View {
        @Environment(\.isFocused) private var focused
        let configuration: Configuration

        var body: some View {
            configuration.label
                .scaleEffect(focused ? 1.08 : configuration.isPressed ? 0.96 : 1)
                .opacity(configuration.isPressed ? 0.85 : 1)
                .shadow(color: .black.opacity(focused ? 0.5 : 0), radius: 16, y: 8)
                .animation(.easeOut(duration: 0.15), value: focused)
                .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
        }
    }
}

/// The white capsule whose fill shows how much has been watched.
struct PlayButton: View {
    @Environment(AppModel.self) private var model
    let item: Item
    let label: String

    private var playSymbol: String {
        #if os(iOS)
        model.remote.canPlayRemotely(item) ? "play.tv.fill" : "play.fill"
        #else
        "play.fill"
        #endif
    }

    var body: some View {
        Button { model.play(item, source: "detail-\(item.id)") } label: {
            Label(label, systemImage: playSymbol)
                .font(.headline)
                .foregroundStyle(Color.imbueInk)
                .frame(maxWidth: .infinity)
                .frame(height: Metrics.playButtonHeight)
                .background {
                    GeometryReader { geometry in
                        ZStack(alignment: .leading) {
                            Color.imbueCream.opacity(0.6)
                            Color.imbueCream.frame(width: geometry.size.width * (item.playedFraction ?? 1))
                        }
                    }
                }
                .clipShape(.capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(PressableButtonStyle())
        .playSource("detail-\(item.id)")
        .frame(maxWidth: Metrics.playButtonMaxWidth)
    }
}

/// Something to do with the item on its detail page, drawn as a round button or a menu entry.
struct DetailAction: Identifiable {
    let title: String
    /// For a toggle that is on, round buttons fill the symbol and menus strike it through.
    let symbol: String
    var isOn = false
    var role: ButtonRole?
    let perform: () -> Void

    var id: String { symbol }
    var buttonSymbol: String { isOn ? "\(symbol).fill" : symbol }
    var menuSymbol: String { isOn ? "\(symbol).slash" : symbol }

    @MainActor var menuButton: some View { Button(title, systemImage: menuSymbol, role: role, action: perform) }
}

/// Round icon buttons under the play button, any `extra` controls, then a link up to the series for episodes and seasons.
struct ActionRow<Extra: View>: View {
    let actions: [DetailAction]
    let series: Item?
    @ViewBuilder let extra: Extra

    var body: some View {
        HStack(spacing: Metrics.actionSpacing) {
            ForEach(actions) { action in
                RoundButton(systemImage: action.buttonSymbol, active: action.isOn, label: action.title, action: action.perform)
            }
            extra
            if let series {
                NavigationLink(value: series) {
                    RoundButton.face(systemImage: "rectangle.stack")
                }
                .buttonStyle(PressableButtonStyle())
                .accessibilityLabel("Go to Series")
            }
        }
    }
}

struct RoundButton: View {
    let systemImage: String
    var active = false
    let label: String
    let action: () -> Void

    static let diameter = Metrics.roundButton

    var body: some View {
        Button(action: action) { Self.face(systemImage: systemImage, active: active) }
            .buttonStyle(PressableButtonStyle())
            .accessibilityLabel(label)
    }

    static func face(systemImage: String, active: Bool = false) -> some View {
        RoundFace(systemImage: systemImage, active: active)
    }
}

/// The round button's look. On tvOS focus turns it white with a dark glyph, as system buttons do; a dark fill
/// that only grows and casts a shadow is barely visible from the couch.
private struct RoundFace: View {
    @Environment(\.isFocused) private var focused
    let systemImage: String
    let active: Bool
    private let diameter = RoundButton.diameter

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: diameter * 0.38, weight: .medium))
            .foregroundStyle(focused ? Color.imbueInk : active ? Color.imbueAccent : .white)
            .frame(width: diameter, height: diameter)
            .background(focused ? Color.white : Color.imbueFill, in: .circle)
            .contentShape(.circle)
            .animation(.easeOut(duration: 0.15), value: focused)
    }
}

/// Overview clamped to a few lines with an inline MORE that expands it.
struct ExpandableText: View {
    let text: String
    private let lineLimit = 3
    @State private var expanded = false
    @State private var fullHeight: CGFloat = 0
    @State private var shownHeight: CGFloat = 0

    var body: some View {
        #if os(tvOS)
        // The whole overview takes focus, so the platter has room and the label flips dark with it.
        Button { withAnimation(.easeInOut(duration: 0.2)) { expanded.toggle() } } label: {
            VStack(alignment: .trailing, spacing: 6) {
                clamped.foregroundStyle(.secondary)
                if truncated || expanded { Text(expanded ? "LESS" : "MORE").font(.caption.bold()) }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .buttonStyle(.plain)
        .disabled(!truncated && !expanded)
        #else
        clamped
            .foregroundStyle(.white.opacity(0.85))
            .overlay(alignment: .bottomTrailing) {
                if truncated && !expanded {
                    Button { withAnimation(.easeInOut(duration: 0.2)) { expanded = true } } label: {
                        Text("MORE")
                            .font(.subheadline.bold())
                            .foregroundStyle(.white)
                            .padding(.leading, 36)
                            .background {
                                LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .imbueBackground, location: 0.45)],
                                               startPoint: .leading, endPoint: .trailing)
                            }
                    }
                    .buttonStyle(.plain)
                }
            }
        #endif
    }

    private var truncated: Bool { fullHeight > shownHeight + 1 }

    private var clamped: some View {
        Text(text)
            .font(.subheadline)
            .lineLimit(expanded ? nil : lineLimit)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self, of: \.size.height) { shownHeight = $0 }
            .background {
                Text(text).font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
                    .hidden()
                    .onGeometryChange(for: CGFloat.self, of: \.size.height) { fullHeight = $0 }
            }
    }
}
