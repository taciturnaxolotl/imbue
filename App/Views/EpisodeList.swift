import ServerKit
import SwiftUI

/// Season chips over the selected season's episodes.
struct SeasonsAndEpisodes: View {
    @Environment(AppModel.self) private var model
    let series: Item
    var initialSeasonID: String?
    @State private var selected: String?

    var body: some View {
        if let client = model.client {
            Loader(refreshKey: model.libraryRevision) { try await client.seasons(of: series.id) } content: { seasons in
                let current = selected ?? defaultSeason(seasons)
                VStack(alignment: .leading, spacing: 16) {
                    if seasons.count > 1 {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 10) {
                                ForEach(seasons) { season in
                                    SeasonChip(title: season.name, selected: season.id == current) { selected = season.id }
                                }
                            }
                        }
                        .contentMargins(.horizontal, screenPadding, for: .scrollContent)
                        .scrollClipDisabled()
                    } else if let only = seasons.first {
                        SectionHeader(title: only.name)
                    }
                    if let current {
                        EpisodeList(seriesID: series.id, seasonID: current).id(current)
                    }
                }
            }
        }
    }

    private func defaultSeason(_ seasons: [Item]) -> String? {
        if let initialSeasonID, seasons.contains(where: { $0.id == initialSeasonID }) { return initialSeasonID }
        return (seasons.first { $0.userData?.played != true } ?? seasons.first)?.id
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
                .foregroundStyle(selected ? .black : .white)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(selected ? Color.white : Color.imbueFill, in: .capsule)
        }
        .buttonStyle(PressableButtonStyle())
    }
}

struct EpisodeList: View {
    @Environment(AppModel.self) private var model
    let seriesID: String
    let seasonID: String

    var body: some View {
        if let client = model.client {
            Loader(refreshKey: model.libraryRevision) { try await client.episodes(of: seriesID, season: seasonID) } content: { episodes in
                LazyVStack(alignment: .leading, spacing: 20) {
                    ForEach(episodes) { EpisodeRow(episode: $0) }
                }
                .padding(.horizontal, screenPadding)
            }
            .frame(minHeight: 120)
        }
    }
}

private struct EpisodeRow: View {
    let episode: Item

    #if os(tvOS)
    private let thumbWidth: CGFloat = 400
    #else
    private let thumbWidth: CGFloat = 150
    #endif

    var body: some View {
        NavigationLink(value: episode) {
            HStack(alignment: .top, spacing: 14) {
                Artwork(item: episode, style: .wide, corner: CardStyle.corner - 4)
                    .frame(width: thumbWidth)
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
        if let position = episode.userData?.resumePosition, let runtime = episode.runtime, runtime > position {
            parts.append("\(formatRuntime(runtime - position)) left")
        }
        if let date = episode.premiereDate { parts.append(date.formatted(date: .abbreviated, time: .omitted)) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
