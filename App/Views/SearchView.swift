import ServerKit
import SwiftUI

/// Search that matches anywhere (titles, shows, overviews, genres, years) and forgives typos. Before
/// typing it offers genres to tap and a few rows to browse, so the tab is never a blank page. Offline it
/// searches the downloads.
struct SearchView: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""

    var body: some View {
        Loader(refreshable: true) { Catalog(index: SearchIndex(items: try await model.everyServer(from: $0) { try await $0.searchable() }.flatMap(\.self))) } offline: { Catalog(index: $0.searchIndex) } content: { catalog in
            if query.trimmingCharacters(in: .whitespaces).isEmpty {
                Suggestions(catalog: catalog) { query = $0 }
            } else {
                SearchResults(catalog: catalog, query: query)
            }
        }
        #if os(iOS)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Titles, plots, genres, years")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { RemoteTargetButton() }
        }
        #else
        .searchable(text: $query, prompt: "Titles, plots, genres, years")
        #endif
        .offlineBanner()
        .tabTitle("Search")
        .imbueScreen()
        .itemDestinations()
    }
}

/// The search index and the browse rows drawn from it, worked out once per load.
private struct Catalog: Sendable, Identifiable {
    let id = UUID()
    let index: SearchIndex
    let genres: [String]
    /// A handful of unwatched titles, reshuffled each time the library loads.
    let picks: [Item]
    let topRated: [Item]

    init(index: SearchIndex) {
        self.index = index
        let titles = index.items.filter { $0.type != .episode }
        let counts = titles.flatMap { $0.genres ?? [] }.reduce(into: [String: Int]()) { $0[$1, default: 0] += 1 }
        genres = counts.sorted { $0.value > $1.value }.prefix(14).map(\.key)
        picks = Array(titles.filter { $0.userData?.played != true }.shuffled().prefix(16))
        topRated = Array(titles.filter { ($0.communityRating ?? 0) > 0 }
            .sorted { ($0.communityRating ?? 0) > ($1.communityRating ?? 0) }.prefix(16))
    }
}

private struct SearchResults: View {
    let catalog: Catalog
    let query: String
    @State private var results: (query: String, items: [Item])?

    private struct Key: Hashable {
        let catalog: Catalog.ID
        let query: String
    }

    var body: some View {
        ItemGrid(items: results?.items ?? [])
            .overlay {
                if let results, results.query == query, results.items.isEmpty { ContentUnavailableView.search(text: query) }
            }
            .task(id: Key(catalog: catalog.id, query: query)) {
                // Waits out a burst of keystrokes, then matches off the main actor.
                try? await Task.sleep(for: .milliseconds(120))
                guard !Task.isCancelled else { return }
                let items = await search(catalog.index, for: query)
                guard !Task.isCancelled else { return }
                results = (query, items)
            }
    }
}

/// Matches on the concurrent pool, stopping early when the calling task is cancelled.
@concurrent private func search(_ index: SearchIndex, for query: String) async -> [Item] {
    index.search(query)
}

/// What the tab shows before there's a query: genre chips, unwatched picks and the best rated.
private struct Suggestions: View {
    let catalog: Catalog
    let pick: (String) -> Void

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
                if !catalog.genres.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        SectionHeader(title: "Genres")
                        GenreChips(genres: catalog.genres, pick: pick)
                    }
                }
                ItemShelf(title: "Something New", items: catalog.picks)
                ItemShelf(title: "Top Rated", items: catalog.topRated)
            }
            .padding(.vertical, 12)
        }
    }
}

private struct GenreChips: View {
    let genres: [String]
    let pick: (String) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(genres, id: \.self) { genre in
                    Button { pick(genre) } label: {
                        Text(genre)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 16).padding(.vertical, 9)
                            .background(Color.imbueFill, in: .capsule)
                            .overlay { Capsule().strokeBorder(Color.imbueAccent.opacity(0.35)) }
                    }
                    .cardButtonStyle()
                }
            }
        }
        .contentMargins(.horizontal, Metrics.screenPadding, for: .scrollContent)
    }
}
