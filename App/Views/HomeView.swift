import ServerKit
import SwiftUI

struct HomeView: View {
    @Environment(AppModel.self) private var model
    @State private var editing = false

    var body: some View {
        Loader(refreshable: true) { try await $0.home() } offline: { $0.home } content: { home in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
                    ForEach(model.homeLayout.visibleRows(libraries: home.latest.map(\.library.id)), id: \.self) { row in
                        HomeRow(row: row, home: home)
                    }
                }
                .padding(.top, 8)
                .padding(.bottom, 32)
            }
            .overlay {
                if home.isEmpty && !model.downloads.hasCompleted {
                    NothingHere(hint: model.isOffline ? "Download a movie or episode to watch it without a connection."
                                                      : "Add some movies or shows to your server.")
                }
            }
            #if os(iOS)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if model.isOffline { OfflineLabel() }
                    RefreshButton()
                    Button("Edit Home", systemImage: "slider.horizontal.3") { editing = true }
                }
            }
            .sheet(isPresented: $editing) {
                NavigationStack { HomeEditor(libraries: home.latest.map(\.library)) }
            }
            #endif
        }
        #if os(tvOS)
        .offlineBanner()
        #endif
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
        case .downloads:
            DownloadsRow()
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

/// The newest downloads, or offline, everything downloaded as movies and shows; each opens the Downloads page.
private struct DownloadsRow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let library = model.offline
        let coming = model.downloads.downloads.count - library.downloads.count
        if model.isOffline {
            ItemShelf(title: "Downloaded Movies", items: library.movies.map(\.item), destination: .downloads)
            ItemShelf(title: "Downloaded Shows", items: library.shows.map(\.series), destination: .downloads)
        } else if library.downloads.isEmpty && coming > 0 {
            // Nothing finished yet, but the page with the progress is still a tap away.
            VStack(alignment: .leading, spacing: 4) {
                SectionHeader(title: "Downloads", destination: .downloads)
                Text("\(coming) on the way").font(.subheadline).foregroundStyle(Color.imbueSecondary)
                    .padding(.horizontal, Metrics.screenPadding)
            }
        } else {
            // Posters like every other row: a movie as itself, episodes as their show, newest first.
            let titles = library.movies.map { ($0.addedAt, $0.item) } + library.shows.map { ($0.addedAt, $0.series) }
            let recent = titles.sorted { $0.0 > $1.0 }.prefix(20).map(\.1)
            ItemShelf(title: "Downloads", items: Array(recent), destination: .downloads)
        }
    }
}
