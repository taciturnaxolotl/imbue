import DownloadKit
import ServerKit
import SwiftUI

/// One download: its saved artwork, what it is and how far it has got. Tapping plays it once complete, else
/// pauses, resumes or retries it.
struct DownloadRow: View {
    @Environment(AppModel.self) private var model
    let download: Download
    let showDetails: (Item) -> Void

    var body: some View {
        let actions = model.downloads.actions(for: download.item)
        let primary = actions.first { $0.role != .destructive }
        let isComplete = download.state == .completed
        Button { isComplete ? model.play(download.item) : primary?.perform() } label: {
            HStack(spacing: 14) {
                LocalArtwork(id: download.id, kinds: download.item.type == .episode ? [.primary, .backdrop] : [.backdrop, .primary])
                VStack(alignment: .leading, spacing: 3) {
                    Text(download.item.name).font(.subheadline.weight(.semibold)).foregroundStyle(.white).lineLimit(1)
                    Text(details).font(.caption).foregroundStyle(Color.imbueSecondary).lineLimit(1)
                    if !isComplete {
                        if let progress = download.progress { ProgressView(value: progress) }
                        Text(download.state.title).font(.caption).foregroundStyle(Color.imbueSecondary).lineLimit(2)
                    }
                }
                Spacer(minLength: 0)
                if !isComplete, let primary {
                    Image(systemName: primary.symbol).font(.title3).foregroundStyle(Color.imbueAccent)
                }
            }
            .contentShape(.rect)
        }
        .contextMenu {
            ForEach(actions) { $0.menuButton }
            Button("Show Details", systemImage: "info.circle") { showDetails(download.item) }
        }
        #if os(iOS)
        .swipeActions {
            ForEach(actions.filter { $0.role == .destructive }) { $0.menuButton }
        }
        #endif
    }

    /// "Show · S1:E4 · High · 1.2 GB", or the year for a movie.
    private var details: String {
        let size = download.bytesOnDisk > 0 ? formatBytes(download.bytesOnDisk) : nil
        return [download.item.byline, download.quality.title, size].compactMap { $0 }.joined(separator: " · ")
    }
}

/// A download's saved picture, read from disk so it shows offline.
struct LocalArtwork: View {
    @Environment(AppModel.self) private var model
    let id: Item.ID
    /// Tried in turn until one was saved.
    let kinds: [ImageKind]

    var body: some View {
        let url = kinds.lazy.compactMap { model.downloads.artworkURL(for: id, kind: $0) }.first
        Color.imbueFill
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay {
                AsyncImage(url: url) { $0.resizable().scaledToFill() } placeholder: { Color.clear }
            }
            .clipShape(RoundedRectangle(cornerRadius: Metrics.cardCorner - 6, style: .continuous))
            .frame(width: Metrics.downloadThumbWidth)
    }
}
