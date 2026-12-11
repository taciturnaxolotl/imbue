import DownloadKit
import ServerKit
import SwiftUI

/// Everything kept for offline: the storage it takes, what is still coming, what was being watched, then movies and
/// shows as poster grids. Reads only the downloads store, so it works offline.
struct DownloadsView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("downloadSort") private var sort = DownloadSort.recent
    /// The titles picked for removal; nil when not selecting.
    @State private var selection: Set<Item.ID>?
    @State private var confirmingRemoveWatched = false

    var body: some View {
        let downloads = model.downloads
        let library = model.offline
        let watched = library.downloads.filter(\.isWatched)
        let movies = sort.sorted(library.movies.map(DownloadedTitle.init(movie:)))
        let shows = sort.sorted(library.shows.map { show in
            DownloadedTitle(show: show, keeping: downloads.keptSeries.contains(show.id) ? downloads.settings.keptEpisodes : nil)
        })
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
                StorageBar().padding(.horizontal, Metrics.screenPadding)
                ActiveDownloads(downloads: downloads.downloads.filter { $0.state != .completed })
                if !library.resume.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        SectionHeader(title: "Continue Watching")
                        HeroCarousel(items: library.resume)
                    }
                }
                DownloadGrid(title: "Movies", titles: movies, selection: $selection)
                DownloadGrid(title: "Shows", titles: shows, selection: $selection)
            }
            .padding(.vertical, 12)
        }
        .overlay {
            if downloads.downloads.isEmpty {
                NothingHere(hint: "Download a movie or episode from its page to watch it without a connection.")
            }
        }
        .toolbar { toolbar(titles: movies + shows, canRemoveWatched: !watched.isEmpty) }
        .confirmationDialog("Remove \(watched.count == 1 ? "1 watched download" : "\(watched.count) watched downloads")?",
                            isPresented: $confirmingRemoveWatched, titleVisibility: .visible) {
            Button("Remove and Free \(formatBytes(watched.reduce(0) { $0 + $1.bytesOnDisk }))", role: .destructive) {
                downloads.delete(watched.map(\.id))
            }
        }
        .offlineBanner()
        .navigationTitle("Downloads")
        .imbueScreen()
    }

    @ToolbarContentBuilder private func toolbar(titles: [DownloadedTitle], canRemoveWatched: Bool) -> some ToolbarContent {
        #if os(iOS)
        if let selected = selection {
            ToolbarItem(placement: .cancellationAction) { Button("Done") { selection = nil } }
            ToolbarItem(placement: .bottomBar) {
                let ids = titles.filter { selected.contains($0.id) }.flatMap(\.downloadIDs)
                Button("Remove \(selected.count == 1 ? "1 Title" : "\(selected.count) Titles")", role: .destructive) {
                    model.downloads.delete(ids)
                    selection = nil
                }
                .disabled(selected.isEmpty)
            }
        } else {
            ToolbarItem(placement: .topBarTrailing) { manageMenu(canSelect: !titles.isEmpty, canRemoveWatched: canRemoveWatched) }
        }
        #else
        ToolbarItem { manageMenu(canSelect: false, canRemoveWatched: canRemoveWatched) }
        #endif
    }

    private func manageMenu(canSelect: Bool, canRemoveWatched: Bool) -> some View {
        Menu {
            Picker("Sort", selection: $sort) {
                ForEach(DownloadSort.allCases) { Text($0.title).tag($0) }
            }
            if canSelect {
                Button("Select", systemImage: "checkmark.circle") { selection = [] }
            }
            Button("Remove Watched", systemImage: "eye.slash") { confirmingRemoveWatched = true }
                .disabled(!canRemoveWatched)
        } label: {
            Label("Manage", systemImage: "ellipsis.circle")
        }
    }
}
