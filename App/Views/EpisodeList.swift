import ServerKit
import SwiftUI

/// Season chips over the selected season's episodes and its download control.
struct SeasonsAndEpisodes: View {
    let seriesID: Item.ID
    let seasons: [Item]
    var initialSeasonID: Item.ID?
    @State private var selected: Item.ID?

    var body: some View {
        let current = seasons.first { $0.id == selected ?? defaultSeason }
        VStack(alignment: .leading, spacing: 16) {
            if seasons.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(seasons) { season in
                            SeasonChip(season: season, selected: season.id == current?.id) { selected = season.id }
                        }
                    }
                }
                .contentMargins(.horizontal, Metrics.screenPadding, for: .scrollContent)
                .scrollClipDisabled()
            } else if let only = seasons.first {
                SectionHeader(title: only.name)
            }
            if let current {
                Loader { try await $0.episodes(of: seriesID, season: current.id) } content: { episodes in
                    VStack(alignment: .leading, spacing: 16) {
                        SeasonBar(season: current, episodes: episodes)
                        EpisodeList(episodes: episodes)
                    }
                }
                .frame(minHeight: 120)
                .id(current.id)
            }
        }
    }

    /// The season being watched, else the first unplayed one, passing over Specials unless that's all there is.
    private var defaultSeason: Item.ID? {
        if let initialSeasonID, seasons.contains(where: { $0.id == initialSeasonID }) { return initialSeasonID }
        let regular = seasons.filter { !$0.isSpecials }
        let candidates = regular.isEmpty ? seasons : regular
        return (candidates.first { $0.userData?.played != true } ?? candidates.first)?.id
    }
}

/// A season's name, with a check once every episode is watched.
private struct SeasonChip: View {
    let season: Item
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(season.name)
                if season.userData?.played == true {
                    Image(systemName: "checkmark")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(selected ? Color.imbueInk.opacity(0.6) : Color.imbueSecondary)
                        .accessibilityLabel("Watched")
                }
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(selected ? Color.imbueInk : .white)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(selected ? Color.imbueCream : Color.imbueFill, in: .capsule)
        }
        .buttonStyle(PressableButtonStyle())
    }
}

/// How many episodes the season has, or how many are downloaded, beside its download control.
private struct SeasonBar: View {
    @Environment(AppModel.self) private var model
    let season: Item
    let episodes: [Item]

    var body: some View {
        let state = model.downloads.state(of: episodes)
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(state.title ?? episodesText(episodes.count))
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Color.imbueSecondary)
                if model.downloads.lastSkippedForSpace > 0 && state.remaining > 0 && !state.isEmpty {
                    Text("Not enough space for the rest").font(.caption).foregroundStyle(Color.imbueAccent)
                }
            }
            Spacer(minLength: 12)
            DownloadButton(item: season, episodes: episodes)
        }
        .padding(.horizontal, Metrics.screenPadding)
    }
}

/// A show's downloaded episodes under their season names, for its page offline.
struct DownloadedSeasons: View {
    let episodes: [Item]

    var body: some View {
        LazyVStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
            ForEach(OfflineLibrary.seasons(episodes)) { season in
                VStack(alignment: .leading, spacing: 16) {
                    SectionHeader(title: season.title)
                    EpisodeList(episodes: season.episodes)
                }
            }
        }
    }
}

struct EpisodeList: View {
    let episodes: [Item]

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 20) {
            ForEach(episodes) { EpisodeRow(episode: $0) }
        }
        .padding(.horizontal, Metrics.screenPadding)
    }
}

/// Opens the episode's page; a long press plays it, flips its watched state or downloads it.
private struct EpisodeRow: View {
    @Environment(AppModel.self) private var model
    let episode: Item
    @State private var flags = FlagToggles()

    var body: some View {
        let shown = flags.applied(to: episode)
        NavigationLink(value: episode) {
            HStack(alignment: .top, spacing: 14) {
                Artwork(item: shown, style: .wide, corner: Metrics.cardCorner - 4)
                    .frame(width: Metrics.episodeThumbWidth)
                    .playSource(source)
                VStack(alignment: .leading, spacing: 3) {
                    Text([episode.indexNumber.map { "\($0)." }, episode.name].compactMap { $0 }.joined(separator: " "))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                    if let detail {
                        Text(detail).font(.caption).foregroundStyle(Color.imbueSecondary)
                    }
                    if let overview = episode.overview {
                        Text(overview).font(.caption).foregroundStyle(Color.imbueSecondary).lineLimit(3)
                    }
                }
                Spacer(minLength: 0)
            }
            .contentShape(.rect)
        }
        .cardButtonStyle()
        .contextMenu {
            Button(shown.userData?.resumePosition == nil ? "Play" : "Resume", systemImage: "play") { model.play(episode, source: source) }
            DetailAction.playFromBeginning(shown, model: model, source: source)?.menuButton
            if !model.isOffline { flags.action(.played, for: shown, model: model).menuButton }
            ForEach(model.downloads.actions(for: episode)) { $0.menuButton }
        }
        .onChange(of: episode) { flags.settle(with: $1) }
    }

    private var source: String { "episode-\(episode.id)" }

    private var detail: String? {
        var parts: [String] = []
        if let runtime = episode.runtime { parts.append(formatRuntime(runtime)) }
        if let remaining = episode.remainingText { parts.append(remaining) }
        if let date = episode.premiereDate { parts.append(date.formatted(date: .abbreviated, time: .omitted)) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
