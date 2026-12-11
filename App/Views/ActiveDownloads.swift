import DownloadKit
import ServerKit
import SwiftUI

/// Downloads still coming as cards with their progress; a queue with nothing running leads with its first, and the
/// rest of the queue folds into one line.
struct ActiveDownloads: View {
    let downloads: [Download]
    @State private var showsQueue = false

    var body: some View {
        let queued = downloads.filter { $0.state == .queued }
        let running = downloads.filter { $0.state != .queued }
        let shown = running.isEmpty ? Array(queued.prefix(1)) : running
        let waiting = running.isEmpty ? Array(queued.dropFirst()) : queued
        if !downloads.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(title: "Downloading")
                VStack(spacing: 10) {
                    ForEach(shown) { ActiveDownloadCard(download: $0) }
                    if showsQueue { ForEach(waiting) { ActiveDownloadCard(download: $0) } }
                    if !waiting.isEmpty { queueToggle(count: waiting.count) }
                }
                .padding(.horizontal, Metrics.screenPadding)
            }
        }
    }

    private func queueToggle(count: Int) -> some View {
        Button { withAnimation(.easeInOut(duration: 0.2)) { showsQueue.toggle() } } label: {
            HStack(spacing: 6) {
                Text(showsQueue ? "Hide queue" : "\(count) more queued")
                Image(systemName: "chevron.down").rotationEffect(.degrees(showsQueue ? 180 : 0))
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(Color.imbueAccent)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
        }
        .cardButtonStyle()
    }
}

/// One download in flight: its art, what it is, a progress bar, how fast and how long, and pause and cancel.
private struct ActiveDownloadCard: View {
    @Environment(AppModel.self) private var model
    let download: Download

    var body: some View {
        HStack(spacing: 14) {
            Artwork(item: download.item, style: .wide, corner: Metrics.cardCorner - 4)
                .frame(width: Metrics.downloadThumbWidth)
            VStack(alignment: .leading, spacing: 4) {
                Text(download.item.showTitle).font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                if let episode = download.item.episodeTitle {
                    Text(episode).font(.caption).foregroundStyle(Color.imbueSecondary)
                }
                ProgressBar(fraction: fraction).padding(.vertical, 2)
                Text(status).font(.caption).foregroundStyle(Color.imbueSecondary).lineLimit(2)
            }
            .lineLimit(1)
            Spacer(minLength: 0)
            ForEach(model.downloads.actions(for: download.item)) { action in
                Button(action: action.perform) {
                    Image(systemName: action.symbol).font(.title2).foregroundStyle(Color.imbueAccent)
                }
                .cardButtonStyle()
                .accessibilityLabel(action.title)
            }
        }
        .padding(12)
        .background(Color.imbueFill, in: RoundedRectangle(cornerRadius: Metrics.cardCorner, style: .continuous))
    }

    private var fraction: Double {
        if let progress = download.progress { return progress }
        guard let expected = download.expectedBytes, expected > 0 else { return 0 }
        return min(Double(download.bytesReceived) / Double(expected), 1)
    }

    private var status: String {
        let transfer = download.transferText
        switch download.state {
        case .downloading: return transfer.isEmpty ? "Starting" : transfer
        case .paused: return transfer.isEmpty ? "Paused" : "Paused · \(transfer)"
        default: return download.state.title
        }
    }
}

private struct ProgressBar: View {
    let fraction: Double

    var body: some View {
        Capsule()
            .fill(.white.opacity(0.15))
            .overlay(alignment: .leading) {
                GeometryReader { geometry in
                    Capsule().fill(Color.imbueAccent).frame(width: geometry.size.width * fraction)
                }
            }
            .frame(height: 6)
            .animation(.linear(duration: 0.3), value: fraction)
    }
}
