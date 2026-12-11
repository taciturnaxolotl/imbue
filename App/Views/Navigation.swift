import ServerKit
import SwiftUI

/// What a "See All" opens.
enum Shelf: Hashable {
    case library(Item)
    case favorites
    case nextUp
    case downloads

    /// Only Downloads lists anything without the server.
    var worksOffline: Bool { self == .downloads }

    var title: String {
        switch self {
        case .library(let library): library.name
        case .favorites: "Favorites"
        case .nextUp: "Next Up"
        case .downloads: "Downloads"
        }
    }
}

struct ShelfView: View {
    let shelf: Shelf

    var body: some View {
        switch shelf {
        case .library(let library): LibraryView(parent: library)
        case .favorites: grid(.poster) { try await $0.favorites(limit: 300) }
        case .nextUp: grid(.wide) { try await $0.nextUp(limit: 100) }
        case .downloads: DownloadsView()
        }
    }

    private func grid(_ style: CardStyle, _ load: @escaping (JellyfinClient) async throws -> [Item]) -> some View {
        Loader(refreshable: true, load) { items in
            ItemGrid(items: items, style: style).overlay { if items.isEmpty { NothingHere() } }
        }
            .navigationTitle(shelf.title)
            .imbueScreen()
    }
}

/// Where tapping an item goes: playable things and shows get a detail page, containers get a grid.
struct ItemDestination: View {
    let item: Item

    var body: some View {
        if item.type.hasDetailPage {
            ItemDetailView(item: item)
        } else {
            LibraryView(parent: item)
        }
    }
}

extension View {
    func itemDestinations() -> some View {
        navigationDestination(for: Item.self) { ItemDestination(item: $0) }
            .navigationDestination(for: Shelf.self) { ShelfView(shelf: $0) }
    }
}
