import ServerKit
import SwiftUI

struct HomeView: View {
    @Environment(AppModel.self) private var model

    struct Rows: Sendable {
        var resume: [Item]
        var nextUp: [Item]
        var latest: [(library: Item, items: [Item])]
    }

    var body: some View {
        if let client = model.client {
            Loader {
                async let resume = client.resume()
                async let nextUp = client.nextUp()
                let libraries = try await client.views().filter { ["movies", "tvshows", "homevideos", nil].contains($0.collectionType) }
                let latest = try await withThrowingTaskGroup(of: (Int, Item, [Item]).self) { group in
                    for (index, library) in libraries.enumerated() {
                        group.addTask { (index, library, try await client.latest(in: library.id)) }
                    }
                    var rows: [(Int, Item, [Item])] = []
                    for try await row in group { rows.append(row) }
                    return rows.sorted { $0.0 < $1.0 }.map { ($0.1, $0.2) }
                }
                return Rows(resume: try await resume, nextUp: try await nextUp, latest: latest)
            } content: { rows in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 28) {
                        ItemRow(title: "Continue Watching", items: rows.resume, shape: .landscape)
                        ItemRow(title: "Next Up", items: rows.nextUp, shape: .landscape)
                        ForEach(rows.latest, id: \.library.id) { row in
                            ItemRow(title: "Latest in \(row.library.name)", items: row.items)
                        }
                    }
                    .padding(.vertical)
                }
            }
            .id(model.libraryRevision)
            .navigationTitle(model.client?.session.serverName ?? "Home")
            .itemDestinations()
        }
    }
}

struct LibrariesView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let client = model.client {
            Loader { try await client.views() } content: { libraries in
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: landscapeWidth), spacing: 20)], spacing: 20) {
                        ForEach(libraries) { library in
                            NavigationLink(value: library) {
                                ItemImage(item: library, width: landscapeWidth)
                                    .aspectRatio(16 / 9, contentMode: .fill)
                                    .overlay(alignment: .bottomLeading) {
                                        Text(library.name).font(.headline).foregroundStyle(.white)
                                            .shadow(radius: 4).padding(10)
                                    }
                                    .clipShape(.rect(cornerRadius: 10))
                            }
                            .cardButtonStyle()
                        }
                    }
                    .padding()
                }
            }
            .navigationTitle("Libraries")
            .itemDestinations()
        }
    }
}
