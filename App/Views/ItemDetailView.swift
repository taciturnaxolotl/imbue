import ServerKit
import SwiftUI

struct ItemDetailView: View {
    @Environment(AppModel.self) private var model
    let item: Item

    var body: some View {
        if let client = model.client {
            Loader { try await client.item(item.id) } content: { detail in
                DetailContent(item: detail)
            }
            .id(model.libraryRevision)
            .navigationTitle(item.seriesName ?? item.name)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
        }
    }
}

private struct DetailContent: View {
    @Environment(AppModel.self) private var model
    @State var item: Item

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                VStack(alignment: .leading, spacing: 14) {
                    if item.type == .episode, let label = item.episodeLabel {
                        Text(label).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    }
                    Text(item.name).font(.largeTitle.bold())
                    facts
                    if item.type.isPlayable { actions }
                    if let tagline = item.taglines?.first { Text(tagline).font(.headline).italic() }
                    if let overview = item.overview { Text(overview).font(.body).foregroundStyle(.secondary) }
                    if let source = item.mediaSources?.first { MediaInfo(source: source) }
                }
                .padding(.horizontal)
                switch item.type {
                case .series: SeasonsAndEpisodes(series: item)
                case .season: Episodes(seriesID: item.seriesID ?? "", seasonID: item.id)
                default: EmptyView()
                }
            }
            .padding(.bottom)
        }
        .ignoresSafeArea(edges: .top)
    }

    private var header: some View {
        ItemImage(item: item, kind: .backdrop, width: 1280)
            .frame(maxWidth: .infinity)
            .aspectRatio(16 / 9, contentMode: .fit)
            .clipped()
            .overlay(alignment: .bottom) {
                LinearGradient(colors: [.clear, Color.black.opacity(0.6)], startPoint: .center, endPoint: .bottom)
            }
    }

    private var facts: some View {
        HStack(spacing: 10) {
            if let year = item.productionYear { Text(String(year)) }
            if let runtime = item.runtime { Text(formatRuntime(runtime)) }
            if let rating = item.officialRating { Text(rating).padding(.horizontal, 4).overlay(RoundedRectangle(cornerRadius: 3).stroke()) }
            if let score = item.communityRating { Label(String(format: "%.1f", score), systemImage: "star.fill") }
            if let genres = item.genres, !genres.isEmpty { Text(genres.prefix(3).joined(separator: ", ")) }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
    }

    private var actions: some View {
        HStack(spacing: 12) {
            if let resume = item.userData?.resumePosition {
                Button { model.play(item) } label: {
                    Label("Resume \(formatTime(resume))", systemImage: "play.fill")
                }
                .buttonStyle(.borderedProminent)
                Button { model.play(item, from: 0) } label: {
                    Label("Restart", systemImage: "arrow.counterclockwise")
                }
                .buttonStyle(.bordered)
            } else {
                Button { model.play(item) } label: { Label("Play", systemImage: "play.fill") }
                    .buttonStyle(.borderedProminent)
            }
            UserDataButtons(item: $item)
        }
    }
}

/// Played and favourite toggles, updated optimistically and rolled back if the server refuses.
struct UserDataButtons: View {
    @Environment(AppModel.self) private var model
    @Binding var item: Item

    var body: some View {
        let played = item.userData?.played == true
        let favorite = item.userData?.isFavorite == true
        Button { toggle(\.played, played) { try await $0.setPlayed(!played, item: item.id) } } label: {
            Label(played ? "Unwatch" : "Watched", systemImage: played ? "checkmark.circle.fill" : "checkmark.circle")
        }
        .buttonStyle(.bordered)
        Button { toggle(\.isFavorite, favorite) { try await $0.setFavorite(!favorite, item: item.id) } } label: {
            Label("Favorite", systemImage: favorite ? "heart.fill" : "heart")
        }
        .buttonStyle(.bordered)
    }

    private func toggle(_ field: WritableKeyPath<UserData, Bool?>, _ current: Bool, _ send: @escaping (JellyfinClient) async throws -> Void) {
        guard let client = model.client else { return }
        item.userData = item.userData ?? UserData()
        item.userData![keyPath: field] = !current
        Task {
            do { try await send(client) } catch { item.userData![keyPath: field] = current }
        }
    }
}

private struct MediaInfo: View {
    let source: MediaSource

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach([MediaStream.Kind.video, .audio, .subtitle], id: \.self) { kind in
                let streams = source.streams(kind)
                if !streams.isEmpty {
                    HStack(alignment: .firstTextBaseline) {
                        Text(kind.rawValue).bold().frame(width: 80, alignment: .leading)
                        Text(streams.prefix(4).map(\.label).joined(separator: " · ") + (streams.count > 4 ? " +\(streams.count - 4)" : ""))
                            .lineLimit(2)
                    }
                }
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}

private struct SeasonsAndEpisodes: View {
    @Environment(AppModel.self) private var model
    let series: Item
    @State private var selected: Item?

    var body: some View {
        if let client = model.client {
            Loader { try await client.seasons(of: series.id) } content: { seasons in
                VStack(alignment: .leading) {
                    Picker("Season", selection: $selected) {
                        ForEach(seasons) { Text($0.name).tag(Optional($0)) }
                    }
                    .pickerStyle(.menu)
                    .padding(.horizontal)
                    if let season = selected ?? seasons.first {
                        Episodes(seriesID: series.id, seasonID: season.id).id(season.id)
                    }
                }
                .onAppear {
                    selected = selected ?? seasons.first { $0.userData?.played != true } ?? seasons.first
                }
            }
        }
    }
}

private struct Episodes: View {
    @Environment(AppModel.self) private var model
    let seriesID: String
    let seasonID: String

    var body: some View {
        if let client = model.client {
            Loader { try await client.episodes(of: seriesID, season: seasonID) } content: { episodes in
                LazyVStack(alignment: .leading, spacing: 16) {
                    ForEach(episodes) { EpisodeRow(episode: $0) }
                }
                .padding(.horizontal)
            }
        }
    }
}

private struct EpisodeRow: View {
    let episode: Item

    var body: some View {
        NavigationLink(value: episode) {
            HStack(alignment: .top, spacing: 14) {
                ItemImage(item: episode, width: landscapeWidth * 0.75)
                    .frame(width: landscapeWidth * 0.75, height: landscapeWidth * 0.75 * 9 / 16)
                    .overlay(alignment: .bottom) { WatchProgress(item: episode) }
                    .overlay(alignment: .topTrailing) { PlayedBadge(item: episode) }
                    .clipShape(.rect(cornerRadius: 6))
                VStack(alignment: .leading, spacing: 4) {
                    Text([episode.indexNumber.map { "\($0)." }, episode.name].compactMap { $0 }.joined(separator: " "))
                        .font(.headline)
                    if let runtime = episode.runtime { Text(formatRuntime(runtime)).font(.caption).foregroundStyle(.secondary) }
                    if let overview = episode.overview {
                        Text(overview).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                    }
                }
                Spacer(minLength: 0)
            }
            .contentShape(.rect)
        }
        .cardButtonStyle()
    }
}
