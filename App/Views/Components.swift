import ServerKit
import SwiftUI

#if os(tvOS)
let posterWidth: CGFloat = 220
let landscapeWidth: CGFloat = 380
#else
let posterWidth: CGFloat = 120
let landscapeWidth: CGFloat = 240
#endif

enum CardShape {
    case poster, landscape

    var width: CGFloat { self == .poster ? posterWidth : landscapeWidth }
    var aspect: CGFloat { self == .poster ? 2 / 3 : 16 / 9 }
}

/// A server image that keeps its frame while loading, so rows don't jump.
struct ItemImage: View {
    @Environment(AppModel.self) private var model
    let item: Item
    var kind: ImageKind = .primary
    var width: CGFloat

    var body: some View {
        AsyncImage(url: model.client?.imageURL(item, kind: kind, maxWidth: Int(width * 2))) { image in
            image.resizable().scaledToFill()
        } placeholder: {
            Rectangle().fill(.quaternary).overlay {
                Image(systemName: item.type == .episode ? "tv" : "film").foregroundStyle(.secondary)
            }
        }
    }
}

struct ItemCard: View {
    let item: Item
    var shape: CardShape = .poster

    var body: some View {
        NavigationLink(value: item) {
            VStack(alignment: .leading, spacing: 6) {
                ItemImage(item: item, width: shape.width)
                    .frame(width: shape.width, height: shape.width / shape.aspect)
                    .overlay(alignment: .bottom) { WatchProgress(item: item) }
                    .overlay(alignment: .topTrailing) { PlayedBadge(item: item) }
                    .clipShape(.rect(cornerRadius: 8))
                Text(shape == .landscape ? (item.seriesName ?? item.name) : item.name)
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                if let subtitle = subtitle {
                    Text(subtitle).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .frame(width: shape.width, alignment: .leading)
        }
        .cardButtonStyle()
    }

    private var subtitle: String? {
        if shape == .landscape, let label = item.episodeLabel { return "\(label) · \(item.name)" }
        return item.productionYear.map(String.init)
    }
}

struct WatchProgress: View {
    let item: Item

    var body: some View {
        if let percent = item.userData?.playedPercentage, percent > 0, item.userData?.played != true {
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Rectangle().fill(.black.opacity(0.5))
                    Rectangle().fill(.tint).frame(width: geometry.size.width * percent / 100)
                }
            }
            .frame(height: 4)
        }
    }
}

struct PlayedBadge: View {
    let item: Item

    var body: some View {
        if item.userData?.played == true {
            Image(systemName: "checkmark.circle.fill")
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, .tint)
                .padding(6)
        } else if let unplayed = item.userData?.unplayedItemCount, unplayed > 0 {
            Text("\(unplayed)")
                .font(.caption2.bold())
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(.tint, in: .capsule)
                .foregroundStyle(.white)
                .padding(6)
        }
    }
}

struct ItemRow: View {
    let title: String
    let items: [Item]
    var shape: CardShape = .poster

    var body: some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.title3.bold()).padding(.horizontal)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 16) {
                        ForEach(items) { ItemCard(item: $0, shape: shape) }
                    }
                    .padding(.horizontal)
                }
                #if os(tvOS)
                .scrollClipDisabled()
                #endif
            }
        }
    }
}

/// Loads once per appearance and shows a retry on failure, so every screen handles errors the same way.
struct Loader<Value: Sendable, Content: View>: View {
    let load: () async throws -> Value
    @ViewBuilder let content: (Value) -> Content
    @State private var result: Result<Value, any Error>?

    var body: some View {
        Group {
            switch result {
            case .success(let value): content(value)
            case .failure(let error):
                ContentUnavailableView {
                    Label("Couldn't load", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(error.localizedDescription)
                } actions: {
                    Button("Try again") { result = nil }
                }
            case nil: ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: result == nil) {
            guard result == nil else { return }
            do { result = .success(try await load()) } catch is CancellationError {} catch { result = .failure(error) }
        }
    }
}

extension View {
    func cardButtonStyle() -> some View {
        #if os(tvOS)
        buttonStyle(.borderless)
        #else
        buttonStyle(.plain)
        #endif
    }

    func itemDestinations() -> some View {
        navigationDestination(for: Item.self) { ItemDestination(item: $0) }
    }
}

/// Where tapping an item goes: playable things and shows get a detail page, containers get a grid.
struct ItemDestination: View {
    let item: Item

    var body: some View {
        switch item.type {
        case .movie, .episode, .video, .musicVideo, .trailer, .series, .season: ItemDetailView(item: item)
        default: LibraryView(parent: item)
        }
    }
}

func formatTime(_ seconds: TimeInterval) -> String {
    guard seconds.isFinite, seconds >= 0 else { return "--:--" }
    let total = Int(seconds)
    let (h, m, s) = (total / 3600, total / 60 % 60, total % 60)
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
}

func formatRuntime(_ seconds: TimeInterval) -> String {
    let minutes = Int(seconds / 60)
    return minutes >= 60 ? "\(minutes / 60)h \(minutes % 60)m" : "\(minutes)m"
}
