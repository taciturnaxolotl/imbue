import ServerKit
import SwiftUI

/// A paged grid of a library, collection or folder.
struct LibraryView: View {
    @Environment(AppModel.self) private var model
    let parent: Item
    @State private var items: [Item] = []
    @State private var total: Int?
    @State private var sort: ItemQuery.Sort = .name
    @State private var error: String?

    private var types: [Item.Kind] {
        switch parent.collectionType {
        case "movies": [.movie]
        case "tvshows": [.series]
        default: []
        }
    }

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: posterWidth), spacing: 16, alignment: .top)], spacing: 20) {
                ForEach(items) { item in
                    ItemCard(item: item).onAppear { if item.id == items.last?.id { Task { await loadMore() } } }
                }
            }
            .padding()
            if let error {
                Text(error).foregroundStyle(.secondary).padding()
            } else if total == nil || items.count < (total ?? 0) {
                ProgressView().padding()
            }
        }
        .overlay {
            if total == 0 { ContentUnavailableView("Nothing here", systemImage: "tray") }
        }
        .navigationTitle(parent.name)
        .toolbar {
            Menu {
                Picker("Sort", selection: $sort) {
                    Text("Name").tag(ItemQuery.Sort.name)
                    Text("Date added").tag(ItemQuery.Sort.dateAdded)
                    Text("Release date").tag(ItemQuery.Sort.premiereDate)
                    Text("Rating").tag(ItemQuery.Sort.rating)
                }
            } label: {
                Label("Sort", systemImage: "arrow.up.arrow.down")
            }
        }
        .task(id: [sort.rawValue, String(model.libraryRevision)]) {
            items = []
            total = nil
            await loadMore()
        }
    }

    private func loadMore() async {
        guard let client = model.client, total.map({ items.count < $0 }) ?? items.isEmpty else { return }
        let query = ItemQuery(parentID: parent.id, types: types, recursive: !types.isEmpty, sort: sort,
                              descending: sort != .name, startIndex: items.count, limit: 60)
        do {
            let page = try await client.items(query)
            guard page.startIndex ?? query.startIndex == items.count else { return }
            items += page.items
            total = page.totalRecordCount
            error = nil
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct SearchView: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var results: [Item] = []

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: posterWidth), spacing: 16, alignment: .top)], spacing: 20) {
                ForEach(results) { ItemCard(item: $0) }
            }
            .padding()
        }
        .overlay {
            if !query.isEmpty && results.isEmpty { ContentUnavailableView.search(text: query) }
        }
        .searchable(text: $query)
        .task(id: query) {
            guard let client = model.client, !query.isEmpty else { return results = [] }
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let found = try? await client.search(query) else { return }
            results = found
        }
        .navigationTitle("Search")
        .itemDestinations()
    }
}
