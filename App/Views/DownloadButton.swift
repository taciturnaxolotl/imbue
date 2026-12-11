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
                    QualityOptions(title: seasonTitle(state), items: episodes, takesWhatFits: true) {
                        downloads.download(episodes, quality: $0)
                    }
                }
                ForEach(actions.filter { $0.role == .destructive }) { $0.menuButton }
            } label: {
                DownloadFace(season: state)
            }
            .downloadMenuStyle(label: state.title ?? "Download \(item.name)")
        } else if item.type.isPlayable {
            let state = downloads[item.id]?.state
            // When the default quality won't fit, a tap opens the menu to say so and offer one that does.
            let fitsDefault = downloads.estimatedBytes(of: [item], quality: downloads.settings.quality).map(downloads.fits) ?? true
            menu(primary: state == nil && !fitsDefault ? nil : actions.first { $0.role != .destructive }) {
                if state == nil {
                    QualityOptions(title: "Download", items: [item], largestFitting: downloads.largestQualityThatFits(item)) {
                        downloads.download(item, quality: $0)
                    } note: {
                        planNote($0, plan: downloads.plan(for: item, quality: $0))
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

    /// Why the plan differs from what was asked for, if it does.
    private func planNote(_ quality: DownloadQuality, plan: DownloadPlan?) -> String? {
        guard let plan else { return nil }
        if plan.fellBack { return "as High: the server doesn't allow originals" }
        return plan.isOriginal && quality != .original ? "the original as it's smaller" : nil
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

/// One entry per quality with what downloading `items` at it takes, the default marked. One that won't fit says so,
/// and the title names one that does when the default doesn't.
private struct QualityOptions: View {
    @Environment(AppModel.self) private var model
    let title: String
    let items: [Item]
    /// The best quality that fits; worked out from the sizes when not given.
    var largestFitting: DownloadQuality?
    /// A season downloads the episodes that fit, so a quality too big for all of them can still be picked.
    var takesWhatFits = false
    let choose: (DownloadQuality) -> Void
    var note: (DownloadQuality) -> String? = { _ in nil }

    var body: some View {
        let downloads = model.downloads
        let fits = { (quality: DownloadQuality) in size(quality).map(downloads.fits) ?? true }
        Section(header(fits: fits)) {
            ForEach(DownloadQuality.allCases) { quality in
                Button { choose(quality) } label: {
                    Text(quality == downloads.settings.quality ? "\(quality.title) (Default)" : quality.title)
                    Text(detail(quality, fits: fits(quality)))
                }
                .disabled(!takesWhatFits && !fits(quality))
            }
        }
    }

    /// "Download · 48 GB free", or "Not enough space for High (5.4 GB). Medium fits (2.7 GB)."
    private func header(fits: (DownloadQuality) -> Bool) -> String {
        let preferred = model.downloads.settings.quality
        if !fits(preferred), let bytes = size(preferred) {
            let short = "Not enough space for \(preferred.title) (\(formatBytes(bytes)))."
            let fitting = largestFitting ?? DownloadQuality.allCases.first { fits($0) && size($0) != nil }
            guard let fitting, let fittingBytes = size(fitting) else { return short }
            return "\(short) \(fitting.title) fits (\(formatBytes(fittingBytes)))."
        }
        return [title, model.downloads.availableCapacity.map { "\(formatBytes($0)) free" }].compactMap { $0 }.joined(separator: " · ")
    }

    private func size(_ quality: DownloadQuality) -> Int64? {
        model.downloads.estimatedBytes(of: items, quality: quality)
    }

    private func detail(_ quality: DownloadQuality, fits: Bool) -> String {
        guard let bytes = size(quality) else { return quality.summary }
        let about = fits ? "About \(formatBytes(bytes))" : "Not enough space (\(formatBytes(bytes)))"
        return [about, note(quality)].compactMap { $0 }.joined(separator: ", ")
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
