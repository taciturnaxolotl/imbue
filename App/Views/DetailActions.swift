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

    var body: some View {
        Button { model.play(item) } label: {
            Label(label, systemImage: "play.fill")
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
        .frame(maxWidth: Metrics.playButtonMaxWidth)
    }
}

/// Something to do with the item on its detail page, drawn as a round button or a menu entry.
struct DetailAction: Identifiable {
    let title: String
    /// For a toggle that is on, round buttons fill the symbol and menus strike it through.
    let symbol: String
    var isOn = false
    let perform: () -> Void

    var id: String { symbol }
    var buttonSymbol: String { isOn ? "\(symbol).fill" : symbol }
    var menuSymbol: String { isOn ? "\(symbol).slash" : symbol }

    /// Only the actions that apply to this item, in the order they appear.
    @MainActor static func all(for item: Binding<Item>, model: AppModel, openURL: OpenURLAction) -> [DetailAction] {
        let value = item.wrappedValue
        let played = value.userData?.played == true
        let favorite = value.userData?.isFavorite == true
        var actions = [
            DetailAction(title: played ? "Mark as Unwatched" : "Mark as Watched", symbol: "eye", isOn: played) {
                model.toggle(.played, on: item)
            },
            DetailAction(title: favorite ? "Remove from Favorites" : "Add to Favorites", symbol: "heart", isOn: favorite) {
                model.toggle(.favorite, on: item)
            },
        ]
        if value.type.isPlayable, value.userData?.resumePosition != nil {
            actions.append(DetailAction(title: "Play from Beginning", symbol: "arrow.counterclockwise") { model.play(value, from: 0) })
        }
        if Metrics.opensLinks, let trailer = value.remoteTrailers?.lazy.compactMap({ $0.url.flatMap(URL.init(string:)) }).first {
            actions.append(DetailAction(title: "Watch Trailer", symbol: "film") { openURL(trailer) })
        }
        return actions
    }
}

/// Round icon buttons under the play button, then a link up to the series for episodes and seasons.
struct ActionRow: View {
    let actions: [DetailAction]
    let series: Item?

    var body: some View {
        HStack(spacing: Metrics.actionSpacing) {
            ForEach(actions) { action in
                RoundButton(systemImage: action.buttonSymbol, active: action.isOn, label: action.title, action: action.perform)
            }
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
        Image(systemName: systemImage)
            .font(.system(size: diameter * 0.38, weight: .medium))
            .foregroundStyle(active ? Color.imbueAccent : .white)
            .frame(width: diameter, height: diameter)
            .background(Color.imbueFill, in: .circle)
            .contentShape(.circle)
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
        Text(text)
            .font(.subheadline)
            .foregroundStyle(.white.opacity(0.85))
            .lineLimit(expanded ? nil : lineLimit)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self, of: \.size.height) { shownHeight = $0 }
            .background {
                Text(text).font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
                    .hidden()
                    .onGeometryChange(for: CGFloat.self, of: \.size.height) { fullHeight = $0 }
            }
            .overlay(alignment: .bottomTrailing) {
                if !expanded && fullHeight > shownHeight + 1 {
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
    }
}
