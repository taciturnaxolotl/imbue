import ServerKit
import SwiftUI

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
            .padding(.horizontal, Metrics.screenPadding)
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
                    .padding(.horizontal, Metrics.screenPadding)
                    .padding(.vertical, 12)
                }
            }
            .navigationTitle("Libraries")
            .imbueScreen()
            .itemDestinations()
        }
    }

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: Metrics.libraryGridMinimum), spacing: Metrics.gridSpacing)]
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
        let shape = RoundedRectangle(cornerRadius: Metrics.cardCorner, style: .continuous)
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
