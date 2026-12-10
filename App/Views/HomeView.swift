import ServerKit
import SwiftUI

struct HomeView: View {
    @Environment(AppModel.self) private var model
    @State private var editing = false
    @State private var refreshes = 0

    var body: some View {
        Loader(refreshable: true) { try await $0.home() } content: { home in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
                    ForEach(model.homeLayout.visibleRows(libraries: home.latest.map(\.library.id)), id: \.self) { row in
                        HomeRow(row: row, home: home)
                    }
                }
                .padding(.top, 8)
                .padding(.bottom, 32)
            }
            .overlay { if home.isEmpty { NothingHere(hint: "Add some movies or shows to your server.") } }
            #if os(iOS)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button("Refresh", systemImage: "arrow.clockwise") { refreshes += 1; model.refresh() }
                        .symbolEffect(.rotate, value: refreshes)
                    Button("Edit Home", systemImage: "slider.horizontal.3") { editing = true }
                }
            }
            .sheet(isPresented: $editing) {
                NavigationStack { HomeEditor(libraries: home.latest.map(\.library)) }
            }
            #endif
        }
        .navigationTitle("Home")
        .imbueScreen()
        .itemDestinations()
    }
}

private struct HomeRow: View {
    let row: HomeLayout.Row
    let home: Home

    var body: some View {
        switch row {
        case .continueWatching:
            if !home.resume.isEmpty { HeroCarousel(items: home.resume) }
        case .nextUp:
            ItemShelf(title: "Next Up", items: home.nextUp, style: .wide, destination: .nextUp)
        case .favorites:
            ItemShelf(title: "Favorites", items: home.favorites, destination: .favorites)
        case .latest(let id):
            if let latest = home.latest.first(where: { $0.library.id == id }) {
                ItemShelf(title: "Latest \(latest.library.name)", items: latest.items, destination: .library(latest.library))
            }
        }
    }
}
