import DownloadKit
import ServerKit
import SwiftUI

/// A movie or a show on the Downloads page, with the downloads it stands for.
struct DownloadedTitle: Identifiable {
    /// The movie, or a stub of the show.
    let item: Item
    let downloadIDs: [Item.ID]
    let bytes: Int64
    let addedAt: Date
    let caption: String
    /// A show's seasons, each deletable on its own.
    var seasons: [OfflineLibrary.Season] = []

    var id: Item.ID { item.id }
}

extension DownloadedTitle {
    /// "2019 · 4.2 GB".
    init(movie: Download) {
        self.init(item: movie.item, downloadIDs: [movie.id], bytes: movie.bytesOnDisk, addedAt: movie.addedAt,
                  caption: [movie.item.yearText, formatBytes(movie.bytesOnDisk)].compactMap { $0 }.joined(separator: " · "))
    }

    /// "6 episodes · 8.1 GB · keeping next 3".
    init(show: OfflineLibrary.Show, keeping: Int?) {
        let parts = [episodesText(show.episodes.count), formatBytes(show.bytes), keeping.map { "keeping next \($0)" }]
        self.init(item: show.series, downloadIDs: show.episodes.map(\.id), bytes: show.bytes, addedAt: show.addedAt,
                  caption: parts.compactMap { $0 }.joined(separator: " · "), seasons: show.seasons)
    }
}

enum DownloadSort: String, CaseIterable, Identifiable {
    case recent, size, name

    var id: Self { self }

    var title: String {
        switch self {
        case .recent: "Recently Added"
        case .size: "Size"
        case .name: "Name"
        }
    }

    func sorted(_ titles: [DownloadedTitle]) -> [DownloadedTitle] {
        switch self {
        case .recent: titles.sorted { $0.addedAt > $1.addedAt }
        case .size: titles.sorted { $0.bytes > $1.bytes }
        case .name: titles.sorted { $0.item.name.localizedStandardCompare($1.item.name) == .orderedAscending }
        }
    }
}

/// A titled poster grid of downloaded titles; while `selection` is non-nil, tapping picks cards instead of opening them.
struct DownloadGrid: View {
    let title: String
    let titles: [DownloadedTitle]
    @Binding var selection: Set<Item.ID>?

    var body: some View {
        if !titles.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                SectionHeader(title: title)
                CardGrid {
                    ForEach(titles) { DownloadedTitleCard(title: $0, selection: $selection) }
                }
            }
        }
    }
}

private struct DownloadedTitleCard: View {
    @Environment(AppModel.self) private var model
    let title: DownloadedTitle
    @Binding var selection: Set<Item.ID>?

    var body: some View {
        if let selected = selection {
            let isSelected = selected.contains(title.id)
            Button { selection?.formSymmetricDifference([title.id]) } label: {
                CardFace(item: title.item, width: nil, caption: title.caption)
                    .opacity(isSelected ? 1 : 0.7)
                    .overlay(alignment: .topTrailing) { SelectionMark(selected: isSelected) }
            }
            .cardButtonStyle()
            .accessibilityAddTraits(isSelected ? .isSelected : [])
        } else {
            ItemCard(item: title.item, width: nil, caption: title.caption)
                .contextMenu {
                    if title.seasons.count > 1 {
                        ForEach(title.seasons) { season in
                            Button("Remove \(season.title)", systemImage: "trash", role: .destructive) {
                                model.downloads.delete(season.episodes.map(\.id))
                            }
                        }
                    }
                    Button(title.seasons.isEmpty ? "Remove Download" : "Remove All Episodes", systemImage: "trash", role: .destructive) {
                        model.downloads.delete(title.downloadIDs)
                    }
                }
        }
    }
}

private struct SelectionMark: View {
    let selected: Bool

    var body: some View {
        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
            .font(.title3)
            .foregroundStyle(selected ? Color.imbueAccent : .white, .black.opacity(0.45))
            .shadow(color: .black.opacity(0.4), radius: 4)
            .padding(8)
    }
}
