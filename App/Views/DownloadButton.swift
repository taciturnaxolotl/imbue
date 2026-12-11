import DownloadKit
import ServerKit
import SwiftUI

/// The round download control: for an item a quality menu, a progress ring, then a checkmark; for a season the
/// same over all its episodes; for a show, keeping its next episodes.
struct DownloadButton: View {
    @Environment(AppModel.self) private var model
    let item: Item
    /// A season's episodes, which it downloads together.
    var episodes: [Item] = []

    var body: some View {
        let downloads = model.downloads
        let actions = downloads.actions(for: item, episodes: episodes)
        if item.type == .series, let keep = actions.first {
            RoundButton(systemImage: "arrow.down", active: downloads.keptSeries.contains(item.id), label: keep.title, action: keep.perform)
        } else if item.type == .season, !episodes.isEmpty {
            let state = downloads.state(of: episodes)
            Menu {
                if state.remaining > 0 {
                    QualityOptions(title: seasonTitle(state)) { downloads.download(episodes, quality: $0) } detail: { quality in
                        sizeText(downloads.estimatedBytes(of: episodes, quality: quality), quality)
                    }
                }
                ForEach(actions.filter { $0.role == .destructive }) { $0.menuButton }
            } label: {
                DownloadFace(season: state)
            }
            .downloadMenuStyle(label: state.title ?? "Download \(item.name)")
        } else if item.type.isPlayable {
            let state = downloads[item.id]?.state
            menu(primary: actions.first { $0.role != .destructive }) {
                if state == nil {
                    QualityOptions(title: "Download") { downloads.download(item, quality: $0) } detail: { quality in
                        itemDetail(quality, plan: downloads.plan(for: item, quality: quality))
                    }
                } else {
                    ForEach(actions) { $0.menuButton }
                }
            } label: {
                DownloadFace(state: state)
            }
            .downloadMenuStyle(label: state?.title ?? "Download")
        }
    }

    /// Tapping runs `primary` and a long press opens the menu; with no primary, tapping opens it.
    @ViewBuilder private func menu(primary: DetailAction?, @ViewBuilder content: () -> some View,
                                   @ViewBuilder label: () -> some View) -> some View {
        if let primary {
            Menu(content: content, label: label, primaryAction: primary.perform)
        } else {
            Menu(content: content, label: label)
        }
    }

    /// "Download Season 2 · 10 episodes", or once some are here, "Download 6 more episodes".
    private func seasonTitle(_ state: SeasonDownloadState) -> String {
        state.isEmpty ? "Download \(item.name) · \(episodesText(state.total))" : "Download \(episodesText(state.remaining)) more"
    }

    private func itemDetail(_ quality: DownloadQuality, plan: DownloadPlan?) -> String {
        let size = sizeText(plan?.estimatedBytes, quality)
        guard let plan else { return size }
        if plan.fellBack { return "\(size), as High: the server doesn't allow originals" }
        if plan.isOriginal && quality != .original { return "\(size), the original as it's smaller" }
        return size
    }

    private func sizeText(_ bytes: Int64?, _ quality: DownloadQuality) -> String {
        bytes.map { "About \(formatBytes($0))" } ?? quality.summary
    }
}

private extension View {
    func downloadMenuStyle(label: String) -> some View {
        menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(PressableButtonStyle())
            .accessibilityLabel(label)
    }
}

/// One entry per quality with `detail` under it, the default marked.
private struct QualityOptions: View {
    @Environment(AppModel.self) private var model
    let title: String
    let choose: (DownloadQuality) -> Void
    let detail: (DownloadQuality) -> String

    var body: some View {
        let preferred = model.downloads.settings.quality
        Section(title) {
            ForEach(DownloadQuality.allCases) { quality in
                Button { choose(quality) } label: {
                    Text(quality == preferred ? "\(quality.title) (Default)" : quality.title)
                    Text(detail(quality))
                }
            }
        }
    }
}

private struct DownloadFace: View {
    let glyph: String
    var done = false
    var fraction: Double?

    var body: some View {
        RoundButton.face(systemImage: glyph, active: done)
            .overlay {
                if let fraction { ProgressRing(fraction: fraction) }
            }
    }
}

extension DownloadFace {
    init(state: Download.State?) {
        let glyph = switch state {
        case nil: "arrow.down"
        case .queued, .downloading: "pause.fill"
        case .paused, .failed, .missing: "arrow.clockwise"
        case .completed: "checkmark"
        }
        let fraction: Double? = switch state {
        case .queued: 0
        case .downloading(let progress): progress
        default: nil
        }
        self.init(glyph: glyph, done: state == .completed, fraction: fraction)
    }

    init(season: SeasonDownloadState) {
        self.init(glyph: season.isComplete ? "checkmark" : "arrow.down", done: season.isComplete,
                  fraction: season.pending > 0 ? season.fraction : nil)
    }
}

/// How far a download has got, drawn around the round button's edge.
private struct ProgressRing: View {
    let fraction: Double
    private let width: CGFloat = 3

    var body: some View {
        ZStack {
            Circle().stroke(.white.opacity(0.15), lineWidth: width)
            Circle()
                .trim(from: 0, to: fraction)
                .stroke(Color.imbueAccent, style: StrokeStyle(lineWidth: width, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.linear(duration: 0.3), value: fraction)
        }
        .padding(width / 2)
    }
}
