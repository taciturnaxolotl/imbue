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
        struct Season: Identifiable {
            let id: String
            let episodes: [Download]
            var title: String {
                let first = episodes[0].item
                return first.seasonName ?? first.parentIndexNumber.map { $0 == 0 ? "Specials" : "Season \($0)" } ?? "Episodes"
            }
        }

        let id: String
        /// In airing order, each season's episodes in order.
        let seasons: [Season]
        var episodes: [Download] { seasons.flatMap(\.episodes) }
        var title: String { seasons[0].episodes[0].item.showTitle }
    }

    let inProgress: [Download]
    let movies: [Download]
    let shows: [Show]

    init(_ downloads: [Download]) {
        let completed = downloads.filter { $0.state == .completed }
        inProgress = downloads.filter { $0.state != .completed }
        movies = completed.filter { $0.item.type != .episode }.sorted { $0.item.name < $1.item.name }
        let episodes = Dictionary(grouping: completed.filter { $0.item.type == .episode }) { $0.item.seriesID ?? $0.item.showTitle }
        shows = episodes
            .map { Show(id: $0.key, seasons: Self.seasons($0.value)) }
            .sorted { $0.title < $1.title }
    }

    /// A show's episodes split by season, Specials last.
    private static func seasons(_ episodes: [Download]) -> [Show.Season] {
        let sorted = episodes.sorted { $0.item.airingOrder.lexicographicallyPrecedes($1.item.airingOrder) }
        return Dictionary(grouping: sorted, by: \.item.airingOrder[0])
            .sorted { $0.key < $1.key }
            .map { Show.Season(id: $0.value[0].item.seasonID ?? String($0.key), episodes: $0.value) }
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

/// A show's row, which unfolds its downloaded episodes beneath it under season headers.
private struct SeriesGroup: View {
    @Environment(AppModel.self) private var model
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
        .contextMenu {
            ForEach(show.seasons) { deleteButton($0) }
            if show.seasons.count > 1 {
                Button("Delete All Episodes", systemImage: "trash", role: .destructive) { model.downloads.delete(show.episodes.map(\.id)) }
            }
        }
        if expanded {
            ForEach(show.seasons) { season in
                Text(season.title)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color.imbueSecondary)
                    .contextMenu { deleteButton(season) }
                ForEach(season.episodes) { DownloadRow(download: $0, showDetails: showDetails) }
            }
        }
    }

    private func deleteButton(_ season: DownloadShelves.Show.Season) -> some View {
        Button("Delete \(season.title)", systemImage: "trash", role: .destructive) { model.downloads.delete(season.episodes.map(\.id)) }
    }

    private var summary: String {
        let bytes = show.episodes.reduce(0) { $0 + $1.bytesOnDisk }
        return "\(episodesText(show.episodes.count)) · \(formatBytes(bytes))"
    }
}
