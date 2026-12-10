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
                .padding(.horizontal, screenPadding + 8)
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
                if let source = item.mediaSources?.first { MediaInfo(source: source).padding(.top, 28) }
            }
            .padding(.bottom, 40)
        }
        .ignoresSafeArea(edges: .top)
        .onScrollGeometryChange(for: CGFloat.self) { max(0, -($0.contentOffset.y + $0.contentInsets.top)) } action: { _, new in
            overscroll = new
        }
        .onChange(of: detail.item) { _, fresh in item = fresh }
        #if os(iOS)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { menu }
        }
        #endif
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
                UserDataToggle.toggle(.played, on: $item, client: model.client)
            }
            Button(favorite ? "Remove from Favorites" : "Add to Favorites", systemImage: favorite ? "heart.slash" : "heart") {
                UserDataToggle.toggle(.favorite, on: $item, client: model.client)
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
