import DownloadKit
import ServerKit
import SwiftUI

/// The detail page's round download control: a quality menu, a progress ring, then a checkmark; for a show, keeping its next episodes.
struct DownloadButton: View {
    @Environment(AppModel.self) private var model
    let item: Item

    var body: some View {
        let downloads = model.downloads
        let actions = downloads.actions(for: item)
        if item.type == .series, let keep = actions.first {
            RoundButton(systemImage: "arrow.down", active: downloads.keptSeries.contains(item.id), label: keep.title, action: keep.perform)
        } else if item.type.isPlayable {
            let state = downloads[item.id]?.state
            menu(primary: actions.first { $0.role != .destructive }) {
                if state == nil {
                    QualityOptions(item: item)
                } else {
                    ForEach(actions) { $0.menuButton }
                }
            } label: {
                DownloadFace(state: state)
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(PressableButtonStyle())
            .accessibilityLabel(state?.title ?? "Download")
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
}

/// One entry per quality with about how big it comes out, the default marked.
private struct QualityOptions: View {
    @Environment(AppModel.self) private var model
    let item: Item

    var body: some View {
        let downloads = model.downloads
        Section("Download") {
            ForEach(DownloadQuality.allCases) { quality in
                Button { downloads.download(item, quality: quality) } label: {
                    Text(quality == downloads.settings.quality ? "\(quality.title) (Default)" : quality.title)
                    Text(detail(quality, plan: downloads.plan(for: item, quality: quality)))
                }
            }
        }
    }

    private func detail(_ quality: DownloadQuality, plan: DownloadPlan?) -> String {
        let size = plan?.estimatedBytes.map { "About \(formatBytes($0))" } ?? quality.summary
        guard let plan else { return size }
        if plan.fellBack { return "\(size), as High: the server doesn't allow originals" }
        if plan.isOriginal && quality != .original { return "\(size), the original as it's smaller" }
        return size
    }
}

private struct DownloadFace: View {
    let state: Download.State?

    var body: some View {
        RoundButton.face(systemImage: glyph, active: state == .completed)
            .overlay {
                if let fraction { ProgressRing(fraction: fraction) }
            }
    }

    private var glyph: String {
        switch state {
        case nil: "arrow.down"
        case .queued, .downloading: "pause.fill"
        case .paused, .failed, .missing: "arrow.clockwise"
        case .completed: "checkmark"
        }
    }

    private var fraction: Double? {
        switch state {
        case .queued: 0
        case .downloading(let progress): progress
        default: nil
        }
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
