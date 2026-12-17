import DownloadKit
import ServerKit
import SwiftUI

/// Everything kept for offline: the storage it takes, the queue, then every downloaded title in one list.
/// Reads only the downloads store, so it works offline.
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
        let movies = library.movies.map(DownloadedTitle.init(movie:))
        let shows = library.shows.map { show in
            DownloadedTitle(show: show, keeping: downloads.keptSeries.contains(show.id) ? downloads.settings.keptEpisodes : nil)
        }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
                #if os(tvOS)
                // tvOS pins a navigation title behind the scrolling content and truncates toolbar items beside
                // it, so the title and menu scroll with the page instead.
                HStack(alignment: .firstTextBaseline) {
                    Text("Downloads").font(.title2.bold())
                    Spacer()
                    manageMenu(canSelect: false, canRemoveWatched: !watched.isEmpty)
                }
                .padding(.horizontal, Metrics.screenPadding)
                #endif
                StorageBar().padding(.horizontal, Metrics.screenPadding)
                ActiveDownloads(downloads: downloads.downloads.filter { $0.state != .completed })
                DownloadedList(titles: sort.sorted(movies + shows), selection: $selection)
            }
            .padding(.vertical, 12)
        }
        .overlay {
            if downloads.downloads.isEmpty {
                NothingHere(hint: "Download a movie or episode from its page to watch it without a connection.")
            }
        }
        #if os(iOS)
        .toolbar { toolbar(titles: movies + shows, canRemoveWatched: !watched.isEmpty) }
        #endif
        .confirmationDialog("Remove \(watched.count == 1 ? "1 watched download" : "\(watched.count) watched downloads")?",
                            isPresented: $confirmingRemoveWatched, titleVisibility: .visible) {
            Button("Remove and Free \(formatBytes(watched.reduce(0) { $0 + $1.bytesOnDisk }))", role: .destructive) {
                downloads.delete(watched.map(\.id))
            }
        }
        .offlineBanner()
        #if os(iOS)
        .navigationTitle("Downloads")
        #endif
        .imbueScreen()
    }

    #if os(iOS)
    @ToolbarContentBuilder private func toolbar(titles: [DownloadedTitle], canRemoveWatched: Bool) -> some ToolbarContent {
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
    }
    #endif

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
