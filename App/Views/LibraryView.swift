import ServerKit
import SwiftUI

/// A paged poster grid of a library, collection or folder.
struct LibraryView: View {
    @Environment(\.client) private var client
    let parent: Item
    @State private var sort: ItemQuery.Sort = .name

    var body: some View {
        // A new sort starts a fresh grid, as does another account.
        LibraryGrid(parent: parent, sort: sort) {
            PageHeader(title: parent.name) { sortMenu }
        }
            .id([client.session.accountID, sort.rawValue])
            .pageTitle(parent.name)
            #if os(iOS)
            .toolbar { sortMenu }
            #endif
            .imbueScreen()
    }

    private var sortMenu: some View {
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
}

private struct LibraryGrid<Header: View>: View {
    @Environment(AppModel.self) private var model
    @Environment(\.client) private var client
    let parent: Item
    let sort: ItemQuery.Sort
    @ViewBuilder let header: Header
    @State private var items: [Item] = []
    @State private var total: Int?
    @State private var error: (any Error)?
    /// The revision the grid last refreshed at, so coming back to the screen doesn't refetch it.
    @State private var loadedRevision: Int?

    private let pageSize = 60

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
                header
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
                        .task(id: items.count) { await loadNextPage() }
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
        .refreshable(alerting: refreshLoaded)
        .task(id: model.libraryRevision) {
            guard model.libraryRevision != loadedRevision else { return }
            try? await refreshLoaded()
        }
    }

    private func query(start: Int, limit: Int) -> ItemQuery {
        ItemQuery(parentID: parent.id, types: types, recursive: !types.isEmpty, sort: sort,
                  descending: sort != .name, startIndex: start, limit: limit)
    }

    /// Appends the page after what's loaded, dropping it if the list changed while it was in flight.
    private func loadNextPage() async {
        guard hasMore, error == nil else { return }
        let start = items.count
        do {
            var page = try await client.items(query(start: start, limit: pageSize))
            guard !Task.isCancelled, start == items.count else { return }
            // So much was added on the server that this page is all on screen already: take the list again, a page longer.
            if !page.items.isEmpty, page.items.allSatisfy({ item in items.contains { $0.id == item.id } }) {
                page = try await client.items(query(start: 0, limit: start + pageSize))
                guard !Task.isCancelled, start == items.count else { return }
                items = []
            }
            // Something added on the server since the last page pushes its end onto this one.
            let new = page.items.filter { item in !items.contains { $0.id == item.id } }
            items += new
            total = new.isEmpty ? items.count : page.totalRecordCount
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error
        }
    }

    /// Refetches what's already on screen in one request so watch state updates without losing the scroll position.
    private func refreshLoaded() async throws {
        let revision = model.libraryRevision
        // Nothing loaded yet: clear any failure or empty result so the pager starts over.
        guard !items.isEmpty else {
            error = nil
            total = nil
            loadedRevision = revision
            return
        }
        let count = items.count
        let page = try await client.items(query(start: 0, limit: count))
        guard !Task.isCancelled else { return }
        // A page landed meanwhile, which this answer doesn't cover.
        guard count == items.count else { return try await refreshLoaded() }
        error = nil
        items = page.items
        total = page.totalRecordCount
        loadedRevision = revision
    }
}
