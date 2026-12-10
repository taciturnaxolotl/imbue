import ServerKit
import SwiftUI

struct SearchView: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var results: [Item] = []

    var body: some View {
        ItemGrid(items: results)
            .overlay {
                if !query.isEmpty && results.isEmpty { ContentUnavailableView.search(text: query) }
            }
            .searchable(text: $query, prompt: "Movies, shows and episodes")
            .task(id: query) {
                guard let client = model.client, !query.isEmpty else { return results = [] }
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled, let found = try? await client.search(query), !Task.isCancelled else { return }
                results = found
            }
            .navigationTitle("Search")
            .imbueScreen()
            .itemDestinations()
    }
}
