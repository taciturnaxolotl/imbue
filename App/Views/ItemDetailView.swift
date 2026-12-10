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
    @State private var item: Item
    @State private var overscroll: CGFloat = 0
    @State private var barOpacity: Double = 0

    init(detail: ItemDetail) {
        self.detail = detail
        _item = State(initialValue: detail.item)
    }

    var body: some View {
        let actions = DetailAction.all(for: $item, model: model, openURL: openURL)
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
                    ActionRow(actions: actions, series: item.series)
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
        .onChange(of: detail.item) { _, fresh in item = fresh }
        .detailChrome(title: compactTitle, barOpacity: barOpacity, actions: actions, webURL: client.webURL(for: item))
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
