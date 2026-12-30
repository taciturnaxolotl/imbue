import DownloadKit
import ServerKit
import SwiftUI

enum CardStyle {
    case poster, wide

    var aspect: CGFloat { self == .poster ? 2 / 3 : 16 / 9 }

    var width: CGFloat { self == .poster ? Metrics.posterWidth : Metrics.wideWidth }

    func imageKinds(for item: Item) -> [ImageKind] { self == .poster ? [.primary] : item.wideImageKinds }
}

/// A server image that keeps its frame while loading; tries each kind in turn until one exists. Downloads' saved
/// art stands in offline, or when the server has none to offer.
struct ItemImage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.client) private var client
    @Environment(\.displayScale) private var scale
    let item: Item
    let kinds: [ImageKind]
    /// The width it is drawn at, in points; the request asks for that many pixels on this screen.
    let width: CGFloat
    /// Bumped to ask the server again after a failure, since AsyncImage never retries on its own.
    @State private var attempt = 0
    @State private var retries = 0
    @State private var failed = false
    private static let retryDelays: [Duration] = [.seconds(3), .seconds(10), .seconds(30), .seconds(60)]

    var body: some View {
        // The server's image, which the URL cache keeps offline too; the download's saved art if that fails.
        let saved = model.downloads.localArtwork(for: item, kinds: kinds)
        let server = (model.client(for: item) ?? client).imageURL(item, preferring: kinds, maxWidth: Int(width * scale))
        image(server ?? saved) { failed in
            if failed, server != nil, let saved { image(saved) { _ in placeholder(failed: true) } } else { placeholder(failed: failed) }
        }
        .id(attempt)
        // A new library revision (reconnecting, or after playback) gives art that ran out of retries another go.
        .onChange(of: model.libraryRevision) {
            guard failed else { return }
            retries = 0
            reload()
        }
    }

    private func image(_ url: URL?, @ViewBuilder fallback: @escaping (Bool) -> some View) -> some View {
        AsyncImage(url: url, transaction: Transaction(animation: .easeOut(duration: 0.2))) { phase in
            if let image = phase.image {
                image.resizable().scaledToFill()
            } else if phase.error != nil, url != nil {
                fallback(true).task { await retry() }
            } else {
                fallback(url == nil)
            }
        }
    }

    /// Waits a little longer each time, then reloads; gives up after the last delay until the next refresh.
    private func retry() async {
        failed = true
        guard !model.isOffline, Self.retryDelays.indices.contains(retries) else { return }
        do { try await Task.sleep(for: Self.retryDelays[retries]) } catch { return }
        retries += 1
        reload()
    }

    private func reload() {
        failed = false
        attempt += 1
    }

    private func placeholder(failed: Bool) -> some View {
        Rectangle().fill(Color.imbueFill).overlay {
            if failed { Image(systemName: item.type.isTV ? "tv" : "film").font(.title2).foregroundStyle(.tertiary) }
        }
    }
}

/// Rounded artwork with the hairline border, unwatched corner, downloaded badge and progress strip.
struct Artwork: View {
    @Environment(AppModel.self) private var model
    let item: Item
    var style: CardStyle = .poster
    var corner: CGFloat = Metrics.cardCorner
    var imageWidth: CGFloat?
    /// Overrides the style's shape, for a banner crop of the same art.
    var aspect: CGFloat?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)
        let item = model.resuming(item)
        Color.clear
            .aspectRatio(aspect ?? style.aspect, contentMode: .fit)
            .overlay { ItemImage(item: item, kinds: style.imageKinds(for: item), width: imageWidth ?? style.width) }
            .overlay(alignment: .topTrailing) {
                if item.isUnwatched { UnwatchedCorner() }
            }
            .overlay(alignment: .topLeading) {
                if model.downloads.isDownloaded(item) { DownloadedBadge(inset: corner * 0.4) }
            }
            .overlay(alignment: .bottom) {
                if let fraction = item.playedFraction { ProgressStrip(fraction: fraction, inset: corner * 0.6) }
            }
            .overlay {
                if let download = model.downloads[item.id], download.state != .completed { DownloadingCover(download: download) }
            }
            .clipShape(shape)
            .overlay { shape.strokeBorder(.white.opacity(0.12), lineWidth: 0.5) }
            .cardHover()
    }
}

private struct UnwatchedCorner: View {
    private let size = Metrics.unwatchedCorner

    var body: some View {
        Path { path in
            path.move(to: .zero)
            path.addLine(to: CGPoint(x: size, y: 0))
            path.addLine(to: CGPoint(x: size, y: size))
            path.closeSubpath()
        }
        .fill(Color.imbueAccent)
        .frame(width: size, height: size)
        .accessibilityLabel("Unwatched")
    }
}

private struct DownloadedBadge: View {
    let inset: CGFloat

    var body: some View {
        Image(systemName: "arrow.down.circle.fill")
            .font(.caption)
            .foregroundStyle(.white, .black.opacity(0.45))
            .padding(inset)
            .accessibilityLabel("Downloaded")
    }
}

/// Frosts the artwork of something still downloading, with a thick ring and its percentage, or a word for a
/// download that isn't moving: Queued, Paused, Failed.
private struct DownloadingCover: View {
    let download: Download

    var body: some View {
        let fraction = download.progress ?? download.expectedBytes.map { Double(download.bytesReceived) / Double(max($0, 1)) } ?? 0
        GeometryReader { geometry in
            let side = min(geometry.size.width, geometry.size.height) * 0.66
            let line = max(side * 0.085, 3)
            ZStack {
                Circle().stroke(.white.opacity(0.22), lineWidth: line)
                Circle().trim(from: 0, to: stalled ? 0 : max(fraction, 0.015))
                    .stroke(ringColor, style: StrokeStyle(lineWidth: line, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.easeOut(duration: 0.3), value: fraction)
                label(fraction: fraction, side: side)
            }
            .frame(width: side, height: side)
            .frame(width: geometry.size.width, height: geometry.size.height)
            .background(.ultraThinMaterial)
        }
        .environment(\.colorScheme, .dark)
        .accessibilityLabel(status ?? "Downloading")
    }

    /// Queued and failed downloads have no progress worth drawing.
    private var stalled: Bool {
        switch download.state {
        case .queued, .failed, .missing: true
        default: false
        }
    }

    private var status: String? {
        switch download.state {
        case .queued: "Queued"
        case .paused: "Paused"
        case .failed, .missing: "Failed"
        default: nil
        }
    }

    private var ringColor: Color {
        download.state == .paused ? .white.opacity(0.7) : .imbueAccent
    }

    @ViewBuilder private func label(fraction: Double, side: CGFloat) -> some View {
        if let status {
            Text(status)
                .font(.system(size: side * 0.17, weight: .bold, design: .rounded))
                .foregroundStyle(.white.opacity(0.9))
                .minimumScaleFactor(0.6)
                .padding(.horizontal, side * 0.12)
        } else {
            Text(fraction, format: .percent.precision(.fractionLength(0)))
                .font(.system(size: side * 0.27, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.white)
                .contentTransition(.numericText(value: fraction))
        }
    }
}

/// An inset capsule along the bottom of artwork showing how much has been watched.
private struct ProgressStrip: View {
    let fraction: Double
    /// Clear of the artwork's rounded corners.
    let inset: CGFloat
    private let height = Metrics.progressHeight

    var body: some View {
        Capsule()
            .fill(.black.opacity(0.55))
            .overlay(alignment: .leading) {
                GeometryReader { geometry in
                    Capsule().fill(Color.imbueAccent).frame(width: max(height, geometry.size.width * fraction))
                }
            }
            .frame(height: height)
            .padding(.horizontal, inset)
            .padding(.bottom, inset)
    }
}

/// Artwork with a title and subtitle underneath, opening the item. `width` nil fills a grid cell.
struct ItemCard: View {
    let item: Item
    var style: CardStyle = .poster
    let width: CGFloat?
    /// Replaces the subtitle, as Downloads does with sizes.
    var caption: String?

    var body: some View {
        NavigationLink(value: item) { CardFace(item: item, style: style, width: width, caption: caption) }
            .cardButtonStyle()
            .offlineDimmed(item)
    }
}

/// What a card draws, for the cards that do something other than open the item.
struct CardFace: View {
    @Environment(\.isFocused) private var focused
    let item: Item
    var style: CardStyle = .poster
    let width: CGFloat?
    var caption: String?

    var body: some View {
        #if os(tvOS)
        // Apple's poster lockup: artwork and labels as siblings in the button's label, so the borderless style
        // lifts the art and slides the labels down with it in one motion. Labels sit grey until focused.
        Artwork(item: item, style: style)
            .frame(width: width)
        Marquee(text: title, active: focused)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(focused ? .white : Color.imbueSecondary)
            .frame(width: width)
        Text(caption ?? subtitle ?? " ").font(.caption).foregroundStyle(Color.imbueSecondary).lineLimit(1)
            .frame(width: width)
        #else
        VStack(alignment: .leading, spacing: 6) {
            Artwork(item: item, style: style)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.subheadline.weight(.medium)).foregroundStyle(.white)
                Text(caption ?? subtitle ?? " ").font(.footnote).foregroundStyle(Color.imbueSecondary)
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: width)
        .contentShape(.rect)
        #endif
    }

    /// Posters name the episode under its show; wide cards name the show over the episode.
    private var title: String { style == .poster ? item.name : item.showTitle }

    private var subtitle: String? {
        switch style {
        case .poster: item.byline
        case .wide: item.episodeTitle ?? item.yearText
        }
    }
}

/// Bold row title with an optional "See All" that opens the full grid.
struct SectionHeader: View {
    let title: String
    var destination: Shelf?

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.title2.bold()).foregroundStyle(.white).lineLimit(1)
            Spacer(minLength: 12)
            if let destination {
                NavigationLink(value: destination) { SeeAllLabel() }
                    .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, Metrics.screenPadding)
    }
}

/// The accent blue at rest; on tvOS, dark ink once focused, since the blue all but vanishes on the white platter.
private struct SeeAllLabel: View {
    @Environment(\.isFocused) private var focused

    var body: some View {
        Text("See All").font(.subheadline.weight(.medium)).foregroundStyle(focused ? Color.imbueInk : Color.imbueAccent)
    }
}

/// A titled horizontal row of cards with a "See All" when they run past the screen; nothing when there are no items.
struct ItemShelf: View {
    let title: String
    let items: [Item]
    var style: CardStyle = .poster
    var destination: Shelf?
    @State private var overflows = false

    var body: some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(title: title, destination: overflows ? destination : nil)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: Metrics.cardSpacing) {
                        ForEach(items, id: \.ref) { ItemCard(item: $0, style: style, width: style.width) }
                    }
                    .scrollTargetLayout()
                }
                .contentMargins(.horizontal, Metrics.screenPadding, for: .scrollContent)
                .scrollTargetBehavior(.viewAligned)
                .scrollClipDisabled()
                .onScrollGeometryChange(for: Bool.self) { $0.contentSize.width > $0.containerSize.width } action: { overflows = $1 }
            }
        }
    }
}

/// A vertical grid of cards that fills the screen.
struct ItemGrid: View {
    let items: [Item]
    var style: CardStyle = .poster
    var title = ""

    var body: some View {
        ScrollView {
            PageHeader(title)
            CardGrid(style: style) {
                ForEach(items, id: \.ref) { ItemCard(item: $0, style: style, width: nil) }
            }
        }
    }
}

/// Adaptive columns sized for the card style, padded to the screen edges.
struct CardGrid<Content: View>: View {
    var style: CardStyle = .poster
    @ViewBuilder let content: Content

    var body: some View {
        let minimum = style == .poster ? Metrics.posterGridMinimum : Metrics.wideGridMinimum
        LazyVGrid(columns: [GridItem(.adaptive(minimum: minimum), spacing: Metrics.cardSpacing, alignment: .top)],
                  spacing: Metrics.gridRowSpacing, content: { content })
            .padding(.horizontal, Metrics.screenPadding)
            .padding(.vertical, 12)
    }
}

/// One line of text that, a moment after becoming `active` and only if too long for its width, scrolls round in a
/// loop as tvOS labels do. Until then it stays exactly as drawn, centred and cut short, so the focus lift moves
/// still text; the strip starts where the cut-short text already sits.
struct Marquee: View {
    let text: String
    let active: Bool
    @State private var textWidth: CGFloat = 0
    @State private var boxWidth: CGFloat = 0
    @State private var rolling = false
    @State private var offset: CGFloat = 0
    private let gap: CGFloat = 40

    var body: some View {
        Text(text).lineLimit(1)
            .frame(maxWidth: .infinity)
            .opacity(rolling ? 0 : 1)
            .onGeometryChange(for: CGFloat.self, of: \.size.width) { boxWidth = $0 }
            .overlay(alignment: .leading) {
                if rolling {
                    HStack(spacing: gap) { Text(text); Text(text) }
                        .fixedSize()
                        .offset(x: offset)
                }
            }
            .background {
                Text(text).fixedSize().hidden()
                    .onGeometryChange(for: CGFloat.self, of: \.size.width) { textWidth = $0 }
            }
            .clipped()
            .task(id: active) {
                rolling = false
                offset = 0
                guard active, textWidth > boxWidth + 1 else { return }
                // Let the lift settle first.
                try? await Task.sleep(for: .seconds(1.2))
                guard !Task.isCancelled else { return }
                rolling = true
                withAnimation(.linear(duration: Double(textWidth + gap) / 60).repeatForever(autoreverses: false)) {
                    offset = -(textWidth + gap)
                }
            }
    }
}
