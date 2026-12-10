import ServerKit
import SwiftUI

/// What a "See All" opens.
enum Shelf: Hashable {
    case library(Item)
    case favorites
    case resume
    case nextUp

    var title: String {
        switch self {
        case .library(let library): library.name
        case .favorites: "Favorites"
        case .resume: "Continue Watching"
        case .nextUp: "Next Up"
        }
    }
}

struct ShelfView: View {
    @Environment(AppModel.self) private var model
    let shelf: Shelf

    var body: some View {
        switch shelf {
        case .library(let library): LibraryView(parent: library)
        case .favorites: grid(.poster) { try await $0.favorites(limit: 300) }
        case .resume: grid(.wide) { try await $0.resume(limit: 100) }
        case .nextUp: grid(.wide) { try await $0.nextUp(limit: 100) }
        }
    }

    private func grid(_ style: CardStyle, _ load: @escaping (JellyfinClient) async throws -> [Item]) -> some View {
        Group {
            if let client = model.client {
                Loader(refreshKey: model.libraryRevision) { try await load(client) } content: { items in
                    ItemGrid(items: items, style: style)
                        .overlay {
                            if items.isEmpty { ContentUnavailableView("Nothing here", systemImage: "tray") }
                        }
                }
            }
        }
        .navigationTitle(shelf.title)
        .imbueScreen()
    }
}

struct ItemGrid: View {
    let items: [Item]
    var style: CardStyle = .poster

    var body: some View {
        ScrollView {
            LazyVGrid(columns: gridColumns(style), spacing: 20) {
                ForEach(items) { item in
                    switch style {
                    case .poster: PosterCard(item: item, width: nil)
                    case .wide: WideCard(item: item, width: nil)
                    }
                }
            }
            .padding(.horizontal, screenPadding)
            .padding(.vertical, 12)
        }
    }
}

/// Every library on the server as a wide tile.
struct LibrariesView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let client = model.client {
            Loader(refreshKey: model.libraryRevision) { try await client.views() } content: { libraries in
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 20) {
                        NavigationLink(value: Shelf.favorites) {
                            LibraryTile(title: "Favorites") { SymbolArt(systemImage: "heart.fill") }
                        }
                        .cardButtonStyle()
                        ForEach(libraries) { library in
                            NavigationLink(value: library) {
                                LibraryTile(title: library.name) {
                                    if library.imageTags?["Primary"] != nil {
                                        ItemImage(item: library, width: 600)
                                    } else {
                                        SymbolArt(systemImage: symbol(for: library))
                                    }
                                }
                            }
                            .cardButtonStyle()
                        }
                    }
                    .padding(.horizontal, screenPadding)
                    .padding(.vertical, 12)
                }
            }
            .navigationTitle("Libraries")
            .imbueScreen()
            .itemDestinations()
        }
    }

    private var columns: [GridItem] {
        #if os(tvOS)
        [GridItem(.adaptive(minimum: 480), spacing: 48)]
        #else
        [GridItem(.adaptive(minimum: 160), spacing: 12)]
        #endif
    }

    private func symbol(for library: Item) -> String {
        switch library.collectionType {
        case "movies": "film"
        case "tvshows": "tv"
        case "music": "music.note"
        case "playlists": "list.bullet"
        case "boxsets": "square.stack"
        default: "folder"
        }
    }
}

/// Stand-in art for libraries the server has no image for.
private struct SymbolArt: View {
    let systemImage: String

    var body: some View {
        LinearGradient(colors: [Color(white: 0.22), Color(white: 0.1)], startPoint: .topLeading, endPoint: .bottomTrailing)
            .overlay {
                Image(systemName: systemImage)
                    .font(.system(size: 40, weight: .semibold))
                    .foregroundStyle(Color.imbueAccent)
            }
    }
}

private struct LibraryTile<Art: View>: View {
    let title: String
    @ViewBuilder let art: () -> Art

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: CardStyle.corner, style: .continuous)
        VStack(alignment: .leading, spacing: 6) {
            Color.clear
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay { art() }
                .clipShape(shape)
                .overlay { shape.strokeBorder(.white.opacity(0.12), lineWidth: 0.5) }
                #if os(tvOS)
                .hoverEffect(.highlight)
                #endif
            Text(title).font(.subheadline.weight(.medium)).foregroundStyle(.white).lineLimit(1)
        }
    }
}
