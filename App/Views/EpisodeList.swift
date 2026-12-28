import ServerKit
import SwiftUI

/// Season chips over the selected season's episodes and its download control.
struct SeasonsAndEpisodes: View {
    @Environment(AppModel.self) private var model
    let seriesID: Item.ID
    let seasons: [Item]
    /// The episode to play next, whose season shows first.
    var next: Item?
    @Environment(\.client) private var client
    @State private var selected: Item.ID?
    @FocusState private var focused: Item.ID?
    /// The seasons fetched so far, so switching to one shows it at once.
    @State private var ready: [Item.ID: [Item]] = [:]
    /// The library revision each season kept ready in the background was fetched at.
    @State private var fetchedAt: [Item.ID: Int] = [:]
    /// How tall the last season stood, held while the next one loads so the page doesn't jump.
    @State private var height: CGFloat = 0

    var body: some View {
        let current = seasons.first { $0.id == selected } ?? seasons.first { $0.id == defaultSeason }
        VStack(alignment: .leading, spacing: 16) {
            if seasons.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(seasons) { season in
                            SeasonChip(season: season, selected: season.id == current?.id) { selected = season.id }
                                .focused($focused, equals: season.id)
                        }
                    }
                }
                .contentMargins(.horizontal, Metrics.screenPadding, for: .scrollContent)
                .scrollClipDisabled()
                #if os(tvOS)
                // A section, so moving down from the centred buttons can't pass the chips by.
                .focusSection()
                .defaultFocus($focused, current?.id, priority: .userInitiated)
                .task(id: focused) {
                    guard let focused, focused != current?.id else { return }
                    // Running along the row shows only the season it stops on.
                    try? await Task.sleep(for: .milliseconds(ready[focused] == nil ? 250 : 100))
                    if !Task.isCancelled { selected = focused }
                }
                #endif
            } else if let only = seasons.first {
                SectionHeader(title: only.name)
            }
            if let current {
                Loader(initial: ready[current.id]) { client in
                    let episodes = try await client.episodes(of: seriesID, season: current.id)
                    ready[current.id] = episodes
                    return episodes
                } content: { episodes in
                    VStack(alignment: .leading, spacing: 16) {
                        SeasonBar(season: current, episodes: episodes)
                        EpisodeList(episodes: episodes, next: next)
                    }
                }
                .frame(minHeight: 120)
                // At its own height, so a spinner stays by the chips rather than halfway down the space held for it.
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: ready[current.id] == nil ? height : nil, alignment: .top)
                .id(current.id)
                .onGeometryChange(for: CGFloat.self, of: \.size.height) { height = $0 }
            }
        }
        // Settled once, so finishing a season's last episode doesn't swap the list out from under the viewer.
        .onChange(of: next?.seasonID, initial: true) { if selected == nil, next != nil { selected = current?.id } }
        .task(id: [ready[current?.id ?? ""] != nil ? 1 : 0, model.libraryRevision]) { await fetchRest(from: current) }
    }

    /// The other seasons, nearest first and one at a time, once the one on screen is in.
    private func fetchRest(from current: Item?) async {
        guard let current, ready[current.id] != nil, let index = seasons.firstIndex(of: current) else { return }
        for (_, season) in seasons.enumerated().sorted(by: { abs($0.offset - index) < abs($1.offset - index) }) where season.id != current.id && fetchedAt[season.id] != model.libraryRevision {
            let revision = model.libraryRevision
            let episodes = try? await client.episodes(of: seriesID, season: season.id)
            guard !Task.isCancelled else { return }
            if let episodes {
                ready[season.id] = episodes
                fetchedAt[season.id] = revision
            }
        }
    }

    /// The season being watched, else the first unplayed one, passing over Specials unless that's all there is.
    private var defaultSeason: Item.ID? {
        if let id = next?.seasonID, seasons.contains(where: { $0.id == id }) { return id }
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
    var next: Item?

    var body: some View {
        LazyVStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
            ForEach(OfflineLibrary.seasons(episodes)) { season in
                VStack(alignment: .leading, spacing: 16) {
                    SectionHeader(title: season.title)
                    EpisodeList(episodes: season.episodes, next: next)
                }
            }
        }
    }
}

struct EpisodeList: View {
    let episodes: [Item]
    var next: Item?

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 20) {
            ForEach(episodes) { EpisodeRow(episode: $0, isNext: $0.id == next?.id) }
        }
        .padding(.horizontal, Metrics.screenPadding)
    }
}

/// Plays the episode; a long press, or the menu beside it on iOS, has everything else.
private struct EpisodeRow: View {
    @Environment(AppModel.self) private var model
    let episode: Item
    let isNext: Bool
    @State private var flags = FlagToggles()

    var body: some View {
        let shown = flags.applied(to: model.resuming(episode))
        HStack(alignment: .top, spacing: 8) {
            Button { model.play(shown, source: source) } label: {
                HStack(alignment: .top, spacing: 14) {
                    Artwork(item: shown, style: .wide, corner: Metrics.cardCorner - 4)
                        .frame(width: Metrics.episodeThumbWidth)
                        .playSource(source)
                    VStack(alignment: .leading, spacing: 3) {
                        Text([episode.indexNumber.map { "\($0)." }, episode.name].compactMap { $0 }.joined(separator: " "))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(isNext ? Color.imbueAccent : .white)
                            .lineLimit(2)
                        if let detail = detail(of: shown) {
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
            .contextMenu { episodeActions(for: shown) }

            #if os(iOS)
            Menu {
                episodeActions(for: shown)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Color.imbueSecondary)
                    .frame(width: 32, height: 32)
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Episode options")
            #endif
        }
        .onChange(of: episode) { flags.settle(with: $1) }
    }

    @ViewBuilder
    private func episodeActions(for shown: Item) -> some View {
        Button(shown.userData?.resumePosition == nil ? "Play" : "Resume", systemImage: "play") {
            model.play(shown, source: source)
        }
        DetailAction.playFromBeginning(shown, model: model, source: source)?.menuButton
        if !model.isOffline { flags.action(.played, for: shown, model: model).menuButton }
        ForEach(model.downloads.actions(for: episode)) { $0.menuButton }
    }

    private var source: String { "episode-\(episode.id)" }

    private func detail(of shown: Item) -> String? {
        var parts: [String] = []
        if let runtime = episode.runtime { parts.append(formatRuntime(runtime)) }
        if let remaining = shown.remainingText { parts.append(remaining) }
        if let date = episode.premiereDate { parts.append(date.formatted(date: .abbreviated, time: .omitted)) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
