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

/// Every downloaded title as one row each, newest or largest first as sorted; while `selection` is non-nil, tapping picks rows.
struct DownloadedList: View {
    let titles: [DownloadedTitle]
    @Binding var selection: Set<Item.ID>?

    var body: some View {
        if !titles.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(title: "Downloaded")
                LazyVStack(spacing: 10) {
                    ForEach(titles) { DownloadedRow(title: $0, selection: $selection) }
                }
                .padding(.horizontal, Metrics.screenPadding)
            }
        }
    }
}

private struct DownloadedRow: View {
    @Environment(AppModel.self) private var model
    let title: DownloadedTitle
    @Binding var selection: Set<Item.ID>?

    var body: some View {
        if let selected = selection {
            let isSelected = selected.contains(title.id)
            Button { selection?.formSymmetricDifference([title.id]) } label: {
                face.overlay(alignment: .trailing) { SelectionMark(selected: isSelected) }
            }
            .cardButtonStyle()
            .accessibilityAddTraits(isSelected ? .isSelected : [])
        } else {
            NavigationLink(value: title.item) { face }
                .cardButtonStyle()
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

    private var face: some View {
        HStack(spacing: 14) {
            Artwork(item: title.item, style: .poster, corner: Metrics.cardCorner - 4)
                .frame(width: Metrics.downloadThumbWidth / 2)
            VStack(alignment: .leading, spacing: 3) {
                Text(title.item.name).font(.subheadline.weight(.semibold)).foregroundStyle(.white).lineLimit(2)
                Text(title.caption).font(.caption).foregroundStyle(Color.imbueSecondary).lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .contentShape(.rect)
    }
}

private struct SelectionMark: View {
    let selected: Bool

    var body: some View {
        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
            .font(.title3)
            .foregroundStyle(selected ? Color.imbueAccent : .white, .black.opacity(0.45))
            .padding(8)
    }
}
