import ServerKit
import SwiftUI

/// Search that matches anywhere (titles, shows, overviews, genres, years) and forgives typos. Before
/// typing it offers genres to tap and a few rows to browse, so the tab is never a blank page.
struct SearchView: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var index: SearchIndex?
    @State private var failed = false

    var body: some View {
        Group {
            if query.trimmingCharacters(in: .whitespaces).isEmpty {
                Suggestions(index: index) { query = $0 }
            } else if let index {
                let results = index.search(query)
                ItemGrid(items: results)
                    .overlay { if results.isEmpty { ContentUnavailableView.search(text: query) } }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .overlay { if failed && index == nil { ContentUnavailableView("Couldn't load the library", systemImage: "wifi.exclamationmark") } }
        .searchable(text: $query, prompt: "Titles, plots, genres, years")
        .task(id: model.libraryRevision) {
            guard let client = model.client else { return }
            do { index = try await client.searchIndex() } catch { failed = true }
        }
        .navigationTitle("Search")
        .imbueScreen()
        .itemDestinations()
    }
}

/// What the tab shows before there's a query: genre chips, recently added, and a handful of
/// unwatched picks that change each visit.
private struct Suggestions: View {
    let index: SearchIndex?
    let pick: (String) -> Void
    @State private var seed = UInt64.random(in: 0...UInt64.max)

    var body: some View {
        let titles = (index?.items ?? []).filter { $0.type != .episode }
        let genres = Self.genres(in: titles)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 28) {
                if !genres.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        SectionHeader(title: "Genres")
                        GenreChips(genres: genres, pick: pick)
                    }
                }
                ItemShelf(title: "Something New", items: picks(from: titles))
                ItemShelf(title: "Top Rated", items: Array(titles.filter { ($0.communityRating ?? 0) > 0 }
                    .sorted { ($0.communityRating ?? 0) > ($1.communityRating ?? 0) }.prefix(16)))
            }
            .padding(.vertical, 12)
        }
        .overlay { if index == nil { ProgressView() } }
    }

    private static func genres(in items: [Item]) -> [String] {
        let counts = items.flatMap { $0.genres ?? [] }.reduce(into: [String: Int]()) { $0[$1, default: 0] += 1 }
        return counts.sorted { $0.value > $1.value }.prefix(14).map(\.key)
    }

    private func picks(from items: [Item]) -> [Item] {
        var generator = SeededGenerator(seed: seed)
        return Array(items.filter { $0.userData?.played != true }.shuffled(using: &generator).prefix(16))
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

/// Stable shuffles for one visit, so the picks don't reshuffle on every redraw.
private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed | 1 }
    mutating func next() -> UInt64 {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return state
    }
}
