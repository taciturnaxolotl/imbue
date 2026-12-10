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

    #if os(tvOS)
    private let height: CGFloat = 76
    #else
    private let height: CGFloat = 52
    #endif

    var body: some View {
        Button { model.play(item) } label: {
            Label(label, systemImage: "play.fill")
                .font(.headline)
                .foregroundStyle(.black)
                .frame(maxWidth: .infinity)
                .frame(height: height)
                .background {
                    GeometryReader { geometry in
                        ZStack(alignment: .leading) {
                            Color(white: 0.72)
                            Color.white.frame(width: geometry.size.width * (item.playedFraction ?? 1))
                        }
                    }
                }
                .clipShape(.capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(PressableButtonStyle())
        #if os(tvOS)
        .frame(maxWidth: 640)
        #endif
    }
}

enum UserDataToggle {
    case played, favorite

    /// Flips the flag optimistically and rolls back if the server refuses.
    @MainActor static func toggle(_ flag: UserDataToggle, on item: Binding<Item>, client: JellyfinClient?) {
        guard let client else { return }
        let id = item.wrappedValue.id
        let field: WritableKeyPath<UserData, Bool?> = flag == .played ? \.played : \.isFavorite
        let current = item.wrappedValue.userData?[keyPath: field] == true
        var data = item.wrappedValue.userData ?? UserData()
        data[keyPath: field] = !current
        item.wrappedValue.userData = data
        Task {
            do {
                switch flag {
                case .played: try await client.setPlayed(!current, item: id)
                case .favorite: try await client.setFavorite(!current, item: id)
                }
            } catch {
                item.wrappedValue.userData?[keyPath: field] = current
            }
        }
    }
}

/// Round icon buttons under the play button; only actions that apply to this item appear.
struct ActionRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @Binding var item: Item
    let trailer: URL?

    var body: some View {
        let played = item.userData?.played == true
        let favorite = item.userData?.isFavorite == true
        HStack(spacing: spacing) {
            RoundButton(systemImage: played ? "eye.fill" : "eye", active: played,
                        label: played ? "Mark as Unwatched" : "Mark as Watched") {
                UserDataToggle.toggle(.played, on: $item, client: model.client)
            }
            RoundButton(systemImage: favorite ? "heart.fill" : "heart", active: favorite,
                        label: favorite ? "Remove from Favorites" : "Add to Favorites") {
                UserDataToggle.toggle(.favorite, on: $item, client: model.client)
            }
            if item.type.isPlayable, item.userData?.resumePosition != nil {
                RoundButton(systemImage: "arrow.counterclockwise", label: "Play from Beginning") {
                    model.play(item, from: 0)
                }
            }
            if let trailer {
                RoundButton(systemImage: "film", label: "Watch Trailer") { openURL(trailer) }
            }
            if [.episode, .season].contains(item.type), let seriesID = item.seriesID {
                NavigationLink(value: Item(id: seriesID, name: item.seriesName ?? "Series", type: .series)) {
                    RoundButton.face(systemImage: "rectangle.stack")
                }
                .buttonStyle(PressableButtonStyle())
                .accessibilityLabel("Go to Series")
            }
        }
    }

    private var spacing: CGFloat {
        #if os(tvOS)
        40
        #else
        22
        #endif
    }
}

struct RoundButton: View {
    let systemImage: String
    var active = false
    let label: String
    let action: () -> Void

    #if os(tvOS)
    static let diameter: CGFloat = 80
    #else
    static let diameter: CGFloat = 52
    #endif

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
    var lineLimit = 3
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
                                LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.45)],
                                               startPoint: .leading, endPoint: .trailing)
                            }
                    }
                    .buttonStyle(.plain)
                }
            }
    }
}

struct RatingsRow: View {
    let item: Item

    var body: some View {
        if item.communityRating != nil || item.criticRating != nil {
            HStack(spacing: 24) {
                if let score = item.communityRating {
                    Label {
                        Text(score, format: .number.precision(.fractionLength(1)))
                    } icon: {
                        Image(systemName: "star.fill").foregroundStyle(.yellow)
                    }
                    .accessibilityLabel("Community rating \(score, format: .number.precision(.fractionLength(1)))")
                }
                if let critic = item.criticRating {
                    let tomato = Color(red: 0.98, green: 0.22, blue: 0.12)
                    Label {
                        Text("\(Int(critic.rounded()))%").foregroundStyle(tomato)
                    } icon: {
                        Image(systemName: critic >= 60 ? "circle.fill" : "circle.slash").foregroundStyle(tomato)
                    }
                    .accessibilityLabel("Critic rating \(Int(critic.rounded())) percent")
                }
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.white)
        }
    }
}

/// The source's video, audio and subtitle tracks.
struct MediaInfo: View {
    let source: MediaSource

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Media Info").font(.title3.bold())
            ForEach([MediaStream.Kind.video, .audio, .subtitle], id: \.self) { kind in
                let streams = source.streams(kind)
                if !streams.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title(kind)).font(.caption.weight(.semibold)).foregroundStyle(.white)
                        Text(streams.prefix(6).map(\.label).joined(separator: "\n") + (streams.count > 6 ? "\n+\(streams.count - 6) more" : ""))
                            .font(.caption).foregroundStyle(Color.imbueSecondary)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, screenPadding)
    }

    private func title(_ kind: MediaStream.Kind) -> String {
        switch kind {
        case .video: "Video"
        case .audio: "Audio"
        case .subtitle: "Subtitles"
        case .other: "Other"
        }
    }
}
