import DownloadKit
import ServerKit
import SwiftUI

/// Everything kept for offline: what is still coming, then movies, then shows by series. Reads only the
/// downloads store, never the server, so it works offline.
struct DownloadsView: View {
    @Environment(AppModel.self) private var model
    @State private var detail: Item?

    var body: some View {
        let shelves = DownloadShelves(model.downloads.downloads)
        Group {
            if model.downloads.downloads.isEmpty {
                NothingHere(hint: "Download a movie or episode from its page to watch it without a connection.")
            } else {
                List {
                    Section { StorageUsage() }
                    section("In Progress", shelves.inProgress)
                    section("Movies", shelves.movies)
                    if !shelves.shows.isEmpty {
                        Section("TV") { ForEach(shelves.shows) { SeriesGroup(show: $0, showDetails: showDetails) } }
                    }
                }
            }
        }
        .navigationTitle("Downloads")
        .navigationDestination(item: $detail) { ItemDetailView(item: $0) }
        .itemDestinations()
        .imbueScreen()
    }

    @ViewBuilder private func section(_ title: String, _ downloads: [Download]) -> some View {
        if !downloads.isEmpty {
            Section(title) { ForEach(downloads) { DownloadRow(download: $0, showDetails: showDetails) } }
        }
    }

    private func showDetails(_ item: Item) { detail = item }
}

/// Downloads sorted into the screen's sections.
private struct DownloadShelves {
    struct Show: Identifiable {
        let id: String
        let episodes: [Download]
        var title: String { episodes[0].item.showTitle }
    }

    let inProgress: [Download]
    let movies: [Download]
    let shows: [Show]

    init(_ downloads: [Download]) {
        let completed = downloads.filter { $0.state == .completed }
        inProgress = downloads.filter { $0.state != .completed }
        movies = completed.filter { $0.item.type != .episode }.sorted { $0.item.name < $1.item.name }
        let episodes = Dictionary(grouping: completed.filter { $0.item.type == .episode }) { $0.item.seriesID ?? $0.item.showTitle }
        let order = { (download: Download) in [download.item.parentIndexNumber ?? 0, download.item.indexNumber ?? 0] }
        shows = episodes
            .map { Show(id: $0.key, episodes: $0.value.sorted { order($0).lexicographicallyPrecedes(order($1)) }) }
            .sorted { $0.title < $1.title }
    }
}

/// "12.4 GB of 25 GB", or just what is used when there is no limit.
struct StorageUsage: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let downloads = model.downloads
        let used = formatBytes(downloads.totalBytes)
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent("Storage Used", value: downloads.settings.storageLimit.map { "\(used) of \(formatBytes($0))" } ?? used)
            if let limit = downloads.settings.storageLimit {
                ProgressView(value: min(Double(downloads.totalBytes) / Double(limit), 1))
            }
        }
    }
}

/// A show's row, which unfolds its downloaded episodes beneath it.
private struct SeriesGroup: View {
    let show: DownloadShelves.Show
    let showDetails: (Item) -> Void
    @State private var expanded = false

    var body: some View {
        Button { withAnimation { expanded.toggle() } } label: {
            HStack(spacing: 14) {
                LocalArtwork(id: show.episodes[0].id, kinds: [.backdrop, .primary])
                VStack(alignment: .leading, spacing: 3) {
                    Text(show.title).font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                    Text(summary).font(.caption).foregroundStyle(Color.imbueSecondary)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color.imbueSecondary)
                    .rotationEffect(.degrees(expanded ? 90 : 0))
            }
            .contentShape(.rect)
        }
        if expanded {
            ForEach(show.episodes) { DownloadRow(download: $0, showDetails: showDetails) }
        }
    }

    private var summary: String {
        let count = show.episodes.count
        let bytes = show.episodes.reduce(0) { $0 + $1.bytesOnDisk }
        return "\(count) \(count == 1 ? "episode" : "episodes") · \(formatBytes(bytes))"
    }
}
