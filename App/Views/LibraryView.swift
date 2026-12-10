import ServerKit
import SwiftUI

/// A paged poster grid of a library, collection or folder.
struct LibraryView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.client) private var client
    let parent: Item
    @State private var items: [Item] = []
    @State private var total: Int?
    @State private var sort: ItemQuery.Sort = .name
    @State private var loadedSort: ItemQuery.Sort?
    @State private var error: (any Error)?

    private let pageSize = 60

    private struct PageKey: Hashable {
        let sort: ItemQuery.Sort
        let count: Int
    }

    private var types: [Item.Kind] {
        switch parent.collectionType {
        case .movies: [.movie]
        case .tvShows: [.series]
        default: []
        }
    }

    private var hasMore: Bool { total.map { items.count < $0 } ?? true }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                CardGrid {
                    ForEach(items) { ItemCard(item: $0, width: nil) }
                }
                if let error, !items.isEmpty {
                    VStack(spacing: 8) {
                        Text("Couldn't load more: \(error.localizedDescription)")
                            .font(.footnote).foregroundStyle(Color.imbueSecondary).multilineTextAlignment(.center)
                        Button("Try again") { self.error = nil }
                    }
                    .padding()
                } else if error == nil, hasMore {
                    // Lazily created as the grid runs out, which pulls the next page.
                    ProgressView()
                        .padding()
                        .task(id: PageKey(sort: sort, count: items.count)) { await loadNextPage() }
                }
            }
        }
        .overlay {
            if let error, items.isEmpty {
                LoadFailure(error: error) { self.error = nil }
            } else if total == 0 {
                NothingHere()
            }
        }
        .navigationTitle(parent.name)
        .toolbar {
            Menu {
                Picker("Sort", selection: $sort) {
                    Text("Name").tag(ItemQuery.Sort.name)
                    Text("Date Added").tag(ItemQuery.Sort.dateAdded)
                    Text("Release Date").tag(ItemQuery.Sort.premiereDate)
                    Text("Rating").tag(ItemQuery.Sort.rating)
                }
            } label: {
                Label("Sort", systemImage: "arrow.up.arrow.down")
            }
        }
        .onChange(of: sort) {
            items = []
            total = nil
            error = nil
        }
        .refreshable { await refreshLoaded() }
        .task(id: model.libraryRevision) { await refreshLoaded() }
        .imbueScreen()
    }

    private func query(start: Int, limit: Int) -> ItemQuery {
        ItemQuery(parentID: parent.id, types: types, recursive: !types.isEmpty, sort: sort,
                  descending: sort != .name, startIndex: start, limit: limit)
    }

    /// Appends the page after what's loaded, dropping it if the sort or list changed while it was in flight.
    private func loadNextPage() async {
        guard hasMore, error == nil else { return }
        let sort = sort
        let start = items.count
        do {
            let page = try await client.items(query(start: start, limit: pageSize))
            guard !Task.isCancelled, sort == self.sort, start == items.count else { return }
            items += page.items
            total = page.totalRecordCount
            loadedSort = sort
        } catch {
            guard !Task.isCancelled, sort == self.sort else { return }
            self.error = error
        }
    }

    /// Refetches what's already on screen in one request so watch state updates without losing the scroll position.
    private func refreshLoaded() async {
        // Nothing loaded yet: clear any failure or empty result so the pager starts over.
        guard !items.isEmpty else {
            error = nil
            total = nil
            return
        }
        guard loadedSort == sort else { return }
        let sort = sort
        let count = items.count
        guard let page = try? await client.items(query(start: 0, limit: count)),
              !Task.isCancelled, sort == self.sort, count == items.count else { return }
        items = page.items
        total = page.totalRecordCount
    }
}
