import ServerKit
import SwiftUI

struct HomeView: View {
    var body: some View {
        Loader(refreshable: true) { try await $0.home() } content: { rows in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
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
            .overlay { if rows.isEmpty { NothingHere(hint: "Add some movies or shows to your server.") } }
        }
        .navigationTitle("Home")
        .imbueScreen()
        .itemDestinations()
    }
}
