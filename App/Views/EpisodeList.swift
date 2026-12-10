import ServerKit
import SwiftUI

/// Season chips over the selected season's episodes.
struct SeasonsAndEpisodes: View {
    let seriesID: Item.ID
    let seasons: [Item]
    var initialSeasonID: Item.ID?
    @State private var selected: Item.ID?

    var body: some View {
        let current = selected ?? defaultSeason
        VStack(alignment: .leading, spacing: 16) {
            if seasons.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(seasons) { season in
                            SeasonChip(title: season.name, selected: season.id == current) { selected = season.id }
                        }
                    }
                }
                .contentMargins(.horizontal, Metrics.screenPadding, for: .scrollContent)
                .scrollClipDisabled()
            } else if let only = seasons.first {
                SectionHeader(title: only.name)
            }
            if let current {
                EpisodeList(seriesID: seriesID, seasonID: current).id(current)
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

private struct SeasonChip: View {
    let title: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(selected ? Color.imbueInk : .white)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(selected ? Color.imbueCream : Color.imbueFill, in: .capsule)
        }
        .buttonStyle(PressableButtonStyle())
    }
}

struct EpisodeList: View {
    let seriesID: Item.ID
    let seasonID: Item.ID

    var body: some View {
        Loader { try await $0.episodes(of: seriesID, season: seasonID) } content: { episodes in
            LazyVStack(alignment: .leading, spacing: 20) {
                ForEach(episodes) { EpisodeRow(episode: $0) }
            }
            .padding(.horizontal, Metrics.screenPadding)
        }
        .frame(minHeight: 120)
    }
}

private struct EpisodeRow: View {
    let episode: Item

    var body: some View {
        NavigationLink(value: episode) {
            HStack(alignment: .top, spacing: 14) {
                Artwork(item: episode, style: .wide, corner: Metrics.cardCorner - 4)
                    .frame(width: Metrics.episodeThumbWidth)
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
    }

    private var detail: String? {
        var parts: [String] = []
        if let runtime = episode.runtime { parts.append(formatRuntime(runtime)) }
        if let remaining = episode.remainingText { parts.append(remaining) }
        if let date = episode.premiereDate { parts.append(date.formatted(date: .abbreviated, time: .omitted)) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
