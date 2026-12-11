import DownloadKit
import Foundation
import ServerKit

/// The finished downloads arranged the way the app browses: Home's rows, shows by season, detail pages and a search
/// index. Reads only what was saved with each download, so every screen built on it works offline.
@MainActor
final class OfflineLibrary {
    struct Season: Identifiable {
        let id: String
        let title: String
        let episodes: [Item]
    }

    struct Show: Identifiable {
        /// A stub of the series, carrying the art tags its episodes saved.
        let series: Item
        /// In airing order.
        let episodes: [Download]
        let seasons: [Season]

        var id: Item.ID { series.id }
        var bytes: Int64 { episodes.reduce(0) { $0 + $1.bytesOnDisk } }
        var addedAt: Date { episodes.map(\.addedAt).max() ?? .distantPast }
    }

    let downloads: [Download]
    let movies: [Download]
    let shows: [Show]

    init(_ completed: [Download]) {
        downloads = completed
        movies = completed.filter { $0.item.type != .episode }.sorted { $0.item.name < $1.item.name }
        let bySeries = Dictionary(grouping: completed.filter { $0.item.type == .episode }) { $0.item.seriesID ?? $0.item.showTitle }
        shows = bySeries.values.map(Self.show).sorted { $0.series.name < $1.series.name }
    }

    /// Whether opening this works offline: a downloaded title, or a show or season with downloaded episodes.
    func has(_ item: Item) -> Bool {
        switch item.type {
        case .series: shows.contains { $0.id == item.id }
        case .season: shows.contains { $0.episodes.contains { $0.item.seasonID == item.id } }
        default: downloads.contains { $0.id == item.id }
        }
    }

    /// Started and not finished, newest download first.
    var resume: [Item] {
        downloads.sorted { $0.addedAt > $1.addedAt }.map(\.item).filter { $0.playedFraction != nil }
    }

    /// Each show's first downloaded episode not yet begun.
    var nextUp: [Item] { shows.compactMap { $0.episodes.lazy.map(\.item).first(where: \.isUnwatched) } }

    var home: Home { Home(resume: resume, nextUp: nextUp, latest: [], favorites: []) }

    private(set) lazy var searchIndex = SearchIndex(items: movies.map(\.item) + shows.map(\.series) + shows.flatMap { $0.episodes.map(\.item) })

    /// A detail page from what was saved: a downloaded item, or a show or season from its downloaded episodes.
    func detail(for item: Item) -> ItemDetail? {
        switch item.type {
        case .series, .season:
            let showID = item.type == .series ? item.id : item.seriesID
            guard let show = shows.first(where: { $0.id == showID }) else { return nil }
            let episodes = show.episodes.map(\.item).filter { item.type == .series || $0.seasonID == item.id }
            guard !episodes.isEmpty else { return nil }
            return ItemDetail(item: item.type == .series ? show.series : item, seasons: [], episodes: episodes,
                              nextEpisode: Item.next(in: episodes), similar: [])
        default:
            return downloads.first { $0.id == item.id }.map { ItemDetail(item: $0.item, seasons: [], similar: []) }
        }
    }

    /// Episodes split by season, in airing order with Specials last.
    static func seasons(_ episodes: [Item]) -> [Season] {
        let sorted = episodes.sorted { $0.airingOrder.lexicographicallyPrecedes($1.airingOrder) }
        return Dictionary(grouping: sorted, by: \.airingOrder[0])
            .sorted { $0.key < $1.key }
            .map { _, episodes in
                let first = episodes[0]
                let title = first.seasonName ?? first.parentIndexNumber.map { $0 == 0 ? "Specials" : "Season \($0)" } ?? "Episodes"
                return Season(id: first.seasonID ?? title, title: title, episodes: episodes)
            }
    }

    private static func show(_ downloads: [Download]) -> Show {
        let episodes = downloads.sorted { $0.item.airingOrder.lexicographicallyPrecedes($1.item.airingOrder) }
        let first = episodes[0].item
        var series = first.series ?? Item(id: first.showTitle, name: first.showTitle, type: .series)
        series.imageTags = first.seriesPrimaryImageTag.map { ["Primary": $0] }
        if first.parentBackdropItemID == series.id { series.backdropImageTags = first.parentBackdropImageTags }
        series.userData = UserData(unplayedItemCount: episodes.filter { $0.item.userData?.played != true }.count)
        return Show(series: series, episodes: episodes, seasons: seasons(episodes.map(\.item)))
    }
}
