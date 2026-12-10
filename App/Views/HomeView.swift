import ServerKit
import SwiftUI

struct HomeView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let client = model.client {
            Loader(refreshKey: model.libraryRevision) {
                try await client.home()
            } content: { rows in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 32) {
                        if !rows.resume.isEmpty { HeroCarousel(items: rows.resume) }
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
                    if rows.isEmpty {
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
}
