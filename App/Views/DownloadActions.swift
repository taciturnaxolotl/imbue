import DownloadKit
import Foundation
import ServerKit

/// "1.2 GB", the way every download size is shown.
func formatBytes(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}

extension Downloads {
    /// What can be done with an item's download as it stands. The first non-destructive one is what a tap does.
    func actions(for item: Item) -> [DetailAction] {
        let id = item.id
        if item.type == .series {
            return keptSeries.contains(id)
                ? [DetailAction(title: "Stop Keeping Episodes Downloaded", symbol: "arrow.down.circle.badge.xmark") { self.keep(series: id, false) }]
                : [DetailAction(title: "Keep Next \(settings.keptEpisodes) Episodes Downloaded", symbol: "arrow.down.circle") { self.keep(series: id, true) }]
        }
        guard item.type.isPlayable else { return [] }
        let cancel = DetailAction(title: "Cancel Download", symbol: "xmark.circle", role: .destructive) { self.delete(id) }
        let remove = DetailAction(title: "Remove Download", symbol: "trash", role: .destructive) { self.delete(id) }
        switch self[id]?.state {
        case nil:
            return [DetailAction(title: "Download", symbol: "arrow.down.circle") { self.download(item) }]
        case .queued, .downloading:
            return [DetailAction(title: "Pause Download", symbol: "pause.circle") { self.pause(id) }, cancel]
        case .paused:
            return [DetailAction(title: "Resume Download", symbol: "arrow.down.circle") { self.retry(id) }, cancel]
        case .failed, .missing:
            return [DetailAction(title: "Retry Download", symbol: "arrow.clockwise.circle") { self.retry(id) }, remove]
        case .completed:
            return [remove]
        }
    }

    var hasCompleted: Bool { downloads.contains { $0.state == .completed } }

    /// Deletes every download and stops keeping series, so none come straight back.
    func removeAll() {
        keptSeries.forEach { keep(series: $0, false) }
        downloads.forEach { delete($0.id) }
    }
}

extension Download.State {
    var title: String {
        switch self {
        case .queued: "Waiting"
        case .downloading(let progress): "Downloading, \(progress.formatted(.percent.precision(.fractionLength(0))))"
        case .paused: "Paused"
        case .failed(let reason): "Failed: \(reason)"
        case .completed: "Downloaded"
        case .missing: "Removed by the system to free space"
        }
    }
}
