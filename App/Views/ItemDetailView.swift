import AetherEngine
import ServerKit
import SwiftUI

struct ItemDetailView: View {
    @Environment(AppModel.self) private var model
    let item: Item
    /// When opened from an episode card (Continue Watching, Next Up, Search), keeps that episode
    /// as the show's play target until it's finished, and opens directly to its season.
    var focusedEpisode: Item?

    var body: some View {
        Loader { client in
            guard let focusedEpisode else { return try await client.detail(for: item) }
            async let fresh = try? client.item(focusedEpisode.id)
            let detail = try await client.detail(for: item)
            return detail.focused(on: focusedEpisode, fresh: model.resuming(await fresh ?? focusedEpisode))
        } offline: { library in
            let detail = library.detail(for: item)
            guard let focusedEpisode else { return detail }
            return detail?.focused(on: focusedEpisode, fresh: detail?.episodes.first { $0.id == focusedEpisode.id })
        } content: {
            DetailContent(detail: $0)
        }
        .imbueScreen()
        .detailBarStyle()
    }
}

private struct DetailContent: View {
    @Environment(AppModel.self) private var model
    @Environment(\.client) private var client
    @Environment(\.openURL) private var openURL
    let detail: ItemDetail
    @State private var flags = FlagToggles()
    @State private var overscroll: CGFloat = 0
    @State private var barOpacity: Double = 0
    @State private var confirmingDelete = false

    private var item: Item { flags.applied(to: model.resuming(detail.item)) }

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
                    ActionRow(actions: actions, series: item.series) { DownloadButton(item: item, episodes: detail.episodes) }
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
        .onChange(of: detail.item) { flags.settle(with: $1) }
        .detailChrome(title: compactTitle, barOpacity: barOpacity, actions: menuActions,
                      webURL: model.isOffline ? nil : client.webURL(for: item))
        .confirmsDeletion(of: item, isPresented: $confirmingDelete)
    }

    @ViewBuilder private var episodes: some View {
        switch item.type {
        case .series where detail.seasons.isEmpty && model.isOffline:
            DownloadedSeasons(episodes: detail.episodes, next: detail.nextEpisode)
        case .series:
            SeasonsAndEpisodes(seriesID: item.id, seasons: detail.seasons, next: detail.nextEpisode)
        case .season:
            EpisodeList(episodes: detail.episodes, next: detail.nextEpisode)
        default:
            EmptyView()
        }
    }

    private struct ScrollState: Equatable {
        var overscroll: CGFloat
        var bar: Double
    }

    /// Only the actions that apply to this item, in the order they appear; offline, those that need no server.
    private var actions: [DetailAction] {
        let restart = DetailAction.playFromBeginning(item, model: model, source: "detail-\(item.id)")
        guard !model.isOffline else { return restart.map { [$0] } ?? [] }
        var actions = [flags.action(.played, for: item, model: model), flags.action(.favorite, for: item, model: model)]
        if let restart { actions.append(restart) }
        if let trailer = item.remoteTrailers?.lazy.compactMap({ $0.url.flatMap(URL.init(string:)).flatMap(Platform.trailerURL) }).first {
            actions.append(DetailAction(title: "Watch Trailer", symbol: "film") {
                openURL(trailer) { opened in
                    if !opened { EngineLog.emit("[imbue] nothing opened trailer \(trailer)", category: .engine) }
                }
            })
        }
        return actions
    }

    private var menuActions: [DetailAction] {
        let delete = model.isOffline ? nil : DetailAction.deleteFromServer(item) { confirmingDelete = true }
        return actions + model.downloads.actions(for: item, episodes: detail.episodes) + [delete].compactMap { $0 }
    }

    /// "Captain Marvel (2019)", or the episode's own name.
    private var compactTitle: String {
        if item.type == .episode { return item.name }
        return item.yearText.map { "\(item.name) (\($0))" } ?? item.name
    }

    private var playTarget: Item? { item.type.isPlayable ? item : detail.nextEpisode.map(model.resuming) }

    private func playLabel(_ target: Item) -> String {
        let prefix = target.userData?.resumePosition.map { "Resume \(formatClock($0))" } ?? "Play"
        guard target.id != item.id, let label = target.episodeLabel else { return prefix }
        return target.userData?.resumePosition == nil ? "Play \(label)" : "Resume \(label)"
    }
}
