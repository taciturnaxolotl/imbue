import ServerKit
import SwiftUI

struct ItemDetailView: View {
    @Environment(AppModel.self) private var model
    let item: Item

    struct Detail: Sendable {
        var item: Item
        /// For a series, the episode the Play button starts.
        var nextEpisode: Item?
    }

    var body: some View {
        if let client = model.client {
            Loader(refreshKey: model.libraryRevision) {
                try await Self.load(item, client)
            } content: { detail in
                DetailContent(detail: detail)
            }
            .imbueScreen()
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            #endif
        }
    }

    private static func load(_ item: Item, _ client: JellyfinClient) async throws -> Detail {
        async let full = client.item(item.id)
        guard item.type == .series else { return Detail(item: try await full) }
        var next = try? await client.nextUp(seriesID: item.id, limit: 1).first
        if next == nil, let season = try? await client.seasons(of: item.id).first {
            next = try? await client.episodes(of: item.id, season: season.id).first
        }
        return Detail(item: try await full, nextEpisode: next)
    }
}

private struct DetailContent: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    let detail: ItemDetailView.Detail
    @State private var item: Item
    @State private var overscroll: CGFloat = 0
    @State private var barOpacity: Double = 0

    init(detail: ItemDetailView.Detail) {
        self.detail = detail
        _item = State(initialValue: detail.item)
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
                    ActionRow(item: $item, trailer: trailerURL)
                    if let overview = item.overview, !overview.isEmpty { ExpandableText(text: overview) }
                    RatingsRow(item: item)
                }
                .padding(.horizontal, Metrics.screenPadding + 8)
                .padding(.top, 4)
                .frame(maxWidth: 900)

                switch item.type {
                case .series:
                    SeasonsAndEpisodes(series: item, initialSeasonID: detail.nextEpisode?.seasonID).padding(.top, 28)
                case .season:
                    EpisodeList(seriesID: item.seriesID ?? "", seasonID: item.id).padding(.top, 28)
                default:
                    EmptyView()
                }
                if [.movie, .series, .video].contains(item.type) { SimilarShelf(item: item) }
                if let source = item.mediaSources?.first { FileInfoFooter(source: source).padding(.top, 36) }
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
        #if os(iOS)
        .hidingSystemScrollEdge()
        .overlay(alignment: .top) {
            VStack(spacing: 0) {
                Color.clear.frame(height: 0)
                Divider().opacity(0.5)
            }
            .background(.ultraThinMaterial, ignoresSafeAreaEdges: .top)
            .opacity(barOpacity)
            .allowsHitTesting(false)
        }
        #endif
        .onChange(of: detail.item) { _, fresh in item = fresh }
        #if os(iOS)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text(compactTitle)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.imbueSecondary)
                    .lineLimit(1)
                    .opacity(barOpacity)
            }
            ToolbarItem(placement: .topBarTrailing) { menu }
        }
        #endif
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

    private var trailerURL: URL? {
        #if os(tvOS)
        nil
        #else
        item.remoteTrailers?.lazy.compactMap { $0.url.flatMap(URL.init(string:)) }.first
        #endif
    }

    #if os(iOS)
    private var menu: some View {
        Menu {
            let played = item.userData?.played == true
            let favorite = item.userData?.isFavorite == true
            Button(played ? "Mark as Unwatched" : "Mark as Watched", systemImage: played ? "eye.slash" : "eye") {
                UserDataToggle.toggle(.played, on: $item, model: model)
            }
            Button(favorite ? "Remove from Favorites" : "Add to Favorites", systemImage: favorite ? "heart.slash" : "heart") {
                UserDataToggle.toggle(.favorite, on: $item, model: model)
            }
            if item.type.isPlayable, item.userData?.resumePosition != nil {
                Button("Play from Beginning", systemImage: "arrow.counterclockwise") { model.play(item, from: 0) }
            }
            if let trailerURL {
                Button("Watch Trailer", systemImage: "film") { openURL(trailerURL) }
            }
            if let server = model.client?.session.server,
               let web = URL(string: server.absoluteString + "/web/#/details?id=\(item.id)") {
                Button("Open in Jellyfin", systemImage: "safari") { openURL(web) }
            }
        } label: {
            Image(systemName: "ellipsis").foregroundStyle(.white)
        }
    }
    #endif
}

private extension View {
    /// The art supplies its own top shading, so iOS 26's automatic blur under the bar would only muddy it.
    @ViewBuilder func hidingSystemScrollEdge() -> some View {
        if #available(iOS 26, tvOS 26, *) {
            scrollEdgeEffectHidden(true, for: .top)
        } else {
            self
        }
    }
}
