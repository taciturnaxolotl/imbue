import ServerKit
import SwiftUI

struct ItemDetailView: View {
    let item: Item

    var body: some View {
        Loader { try await $0.detail(for: item) } content: { DetailContent(detail: $0) }
            .imbueScreen()
            .detailBarStyle()
    }
}

private struct DetailContent: View {
    @Environment(AppModel.self) private var model
    @Environment(\.client) private var client
    @Environment(\.openURL) private var openURL
    let detail: ItemDetail
    /// Flags toggled here that the fetched item doesn't show yet.
    @State private var pending: [UserFlag: Bool] = [:]
    /// The latest request per flag; each waits for the one before so the server sees them in order.
    @State private var requests: [UserFlag: Task<Void, Never>] = [:]
    @State private var overscroll: CGFloat = 0
    @State private var barOpacity: Double = 0

    /// The fetched item with pending toggles applied.
    private var item: Item {
        guard !pending.isEmpty else { return detail.item }
        var item = detail.item
        var data = item.userData ?? UserData()
        for (flag, on) in pending { data[keyPath: flag.field] = on }
        item.userData = data
        return item
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                DetailHeader(item: item, stretch: overscroll)
                VStack(spacing: 18) {
                    MetadataRow(item: item)
                    if let genres = item.genres, !genres.isEmpty {
                        Text(genres.prefix(4).joined(separator: ", "))
                            .font(.subheadline).foregroundStyle(Color.imbueSecondary)
                            .multilineTextAlignment(.center)
                    }
                    if let target = playTarget { PlayButton(item: target, label: playLabel(target)) }
                    ActionRow(actions: actions, series: item.series) { DownloadButton(item: item) }
                    if let overview = item.overview, !overview.isEmpty { ExpandableText(text: overview) }
                    RatingsRow(item: item)
                }
                .padding(.horizontal, Metrics.screenPadding + 8)
                .padding(.top, 4)
                .frame(maxWidth: Metrics.detailMaxWidth)

                Group {
                    episodes
                    if !detail.similar.isEmpty { ItemShelf(title: "More Like This", items: detail.similar) }
                    if let source = item.mediaSources?.first { FileInfoFooter(source: source) }
                }
                .padding(.top, Metrics.sectionSpacing)
            }
            .padding(.bottom, 40)
        }
        .ignoresSafeArea(edges: .top)
        .onScrollGeometryChange(for: ScrollState.self) { geometry in
            let scrolled = geometry.contentOffset.y + geometry.contentInsets.top
            let fadeStart = geometry.containerSize.height * Metrics.headerFraction - 160
            return ScrollState(overscroll: max(0, -scrolled), bar: min(max((scrolled - fadeStart) / 60, 0), 1))
        } action: { _, new in
            overscroll = new.overscroll
            barOpacity = new.bar
        }
        .onChange(of: detail.item) { _, fresh in
            pending = pending.filter { fresh.userData?[keyPath: $0.key.field] != $0.value }
        }
        .detailChrome(title: compactTitle, barOpacity: barOpacity, actions: actions + model.downloads.actions(for: item), webURL: client.webURL(for: item))
    }

    @ViewBuilder private var episodes: some View {
        switch item.type {
        case .series:
            SeasonsAndEpisodes(seriesID: item.id, seasons: detail.seasons, initialSeasonID: detail.nextEpisode?.seasonID)
        case .season:
            if let seriesID = item.seriesID { EpisodeList(seriesID: seriesID, seasonID: item.id) }
        default:
            EmptyView()
        }
    }

    private struct ScrollState: Equatable {
        var overscroll: CGFloat
        var bar: Double
    }

    /// Only the actions that apply to this item, in the order they appear.
    private var actions: [DetailAction] {
        let played = item.userData?.played == true
        let favorite = item.userData?.isFavorite == true
        var actions = [
            DetailAction(title: played ? "Mark as Unwatched" : "Mark as Watched", symbol: "eye", isOn: played) { toggle(.played) },
            DetailAction(title: favorite ? "Remove from Favorites" : "Add to Favorites", symbol: "heart", isOn: favorite) {
                toggle(.favorite)
            },
        ]
        if item.type.isPlayable, item.userData?.resumePosition != nil {
            actions.append(DetailAction(title: "Play from Beginning", symbol: "arrow.counterclockwise") { model.play(item, from: 0, source: "detail-\(item.id)") })
        }
        if Platform.opensLinks, let trailer = item.remoteTrailers?.lazy.compactMap({ $0.url.flatMap(URL.init(string:)) }).first {
            actions.append(DetailAction(title: "Watch Trailer", symbol: "film") { openURL(trailer) })
        }
        return actions
    }

    /// Flips a flag on screen at once, then on the server, rolling back if the server refuses.
    private func toggle(_ flag: UserFlag) {
        let id = item.id
        let on = item.userData?[keyPath: flag.field] != true
        pending[flag] = on
        let previous = requests[flag]
        requests[flag] = Task {
            await previous?.value
            do {
                try await model.set(flag, on, for: id)
            } catch {
                if pending[flag] == on { pending[flag] = nil }
            }
        }
    }

    /// "Captain Marvel (2019)", or the episode's own name.
    private var compactTitle: String {
        if item.type == .episode { return item.name }
        return item.yearText.map { "\(item.name) (\($0))" } ?? item.name
    }

    private var playTarget: Item? {
        if item.type.isPlayable { return item }
        return item.type == .series ? detail.nextEpisode : nil
    }

    private func playLabel(_ target: Item) -> String {
        let prefix = target.userData?.resumePosition.map { "Resume \(formatClock($0))" } ?? "Play"
        guard target.id != item.id, let label = target.episodeLabel else { return prefix }
        return target.userData?.resumePosition == nil ? "Play \(label)" : "Resume \(label)"
    }
}
