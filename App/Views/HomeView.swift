import ServerKit
import SwiftUI

struct HomeView: View {
    @Environment(AppModel.self) private var model

    struct Rows: Sendable {
        var resume: [Item]
        var nextUp: [Item]
        var latest: [(library: Item, items: [Item])]
        var favorites: [Item]
        var libraries: [Item]
    }

    var body: some View {
        if let client = model.client {
            Loader(refreshKey: model.libraryRevision) {
                try await Self.rows(client)
            } content: { rows in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 32) {
                        if !rows.resume.isEmpty { HeroCarousel(items: rows.resume) }
                        LibraryShelf(libraries: rows.libraries)
                        ItemShelf(title: "Next Up", items: rows.nextUp, style: .wide, destination: .nextUp)
                        ForEach(rows.latest, id: \.library.id) { row in
                            ItemShelf(title: "Latest \(row.library.name)", items: row.items, destination: .library(row.library))
                        }
                        ItemShelf(title: "Favorites", items: rows.favorites, destination: .favorites)
                    }
                    .padding(.top, 8)
                    .padding(.bottom, 32)
                }
                .overlay {
                    if rows.resume.isEmpty && rows.nextUp.isEmpty && rows.latest.allSatisfy(\.items.isEmpty) && rows.favorites.isEmpty {
                        ContentUnavailableView("Nothing here yet", systemImage: "film.stack",
                                               description: Text("Add some movies or shows to your server."))
                    }
                }
            }
            .navigationTitle("Home")
            .imbueScreen()
            .itemDestinations()
        }
    }

    private static func rows(_ client: JellyfinClient) async throws -> Rows {
        async let resume = client.resume()
        async let nextUp = client.nextUp()
        async let favorites = client.favorites(limit: 24)
        let views = try await client.views()
        let libraries = views.filter { ["movies", "tvshows", "homevideos", nil].contains($0.collectionType) }
        let latest = try await withThrowingTaskGroup(of: (Int, Item, [Item]).self) { group in
            for (index, library) in libraries.enumerated() {
                group.addTask { (index, library, try await client.latest(in: library.id)) }
            }
            var rows: [(Int, Item, [Item])] = []
            for try await row in group { rows.append(row) }
            return rows.sorted { $0.0 < $1.0 }.map { ($0.1, $0.2) }
        }
        return Rows(resume: try await resume, nextUp: try await nextUp, latest: latest, favorites: try await favorites, libraries: views)
    }
}
