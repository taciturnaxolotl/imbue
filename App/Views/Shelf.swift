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
