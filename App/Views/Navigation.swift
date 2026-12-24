import ServerKit
import SwiftUI

/// What a "See All" opens.
enum Shelf: Hashable {
    case library(Item)
    case favorites
    case nextUp
    case downloads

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
    @Environment(AppModel.self) private var model
    let shelf: Shelf

    var body: some View {
        switch shelf {
        case .library(let library): LibraryView(parent: library).environment(\.signedInClient, model.client(for: library))
        case .favorites: grid(.poster) { [model] in Home.interleaved(try await model.everyServer(from: $0) { try await $0.favorites(limit: 300) }) }
        case .nextUp: grid(.wide) { [model] in Home.interleaved(try await model.everyServer(from: $0) { try await $0.nextUp(limit: 100) }) }
        case .downloads: DownloadsView()
        }
    }

    private func grid(_ style: CardStyle, _ load: @escaping (JellyfinClient) async throws -> [Item]) -> some View {
        Loader(refreshable: true, load) { items in
            ItemGrid(items: items, style: style, title: shelf.title).overlay { if items.isEmpty { NothingHere() } }
        }
            .pageTitle(shelf.title)
            .imbueScreen()
    }
}

/// Where tapping an item goes: episodes open their show's page focused on that episode, other playable
/// things and shows get a detail page, and containers get a grid.
struct ItemDestination: View {
    @Environment(AppModel.self) private var model
    @Environment(\.signedInClient) private var shown
    let item: Item

    var body: some View {
        Group {
            if item.type == .episode, let series = item.series {
                ItemDetailView(item: series, focusedEpisode: item)
            } else if item.type.hasDetailPage {
                ItemDetailView(item: item)
            } else {
                LibraryView(parent: item)
            }
        }
        // Everything under an item talks to the server it came from, which isn't always the account shown.
        .environment(\.signedInClient, model.client(for: item) ?? shown)
    }
}

extension View {
    func itemDestinations() -> some View {
        navigationDestination(for: Item.self) { ItemDestination(item: $0) }
            .navigationDestination(for: Shelf.self) { ShelfView(shelf: $0) }
    }
}
