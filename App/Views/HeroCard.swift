import ServerKit
import SwiftUI

/// The big swipeable Continue Watching cards at the top of Home.
struct HeroCarousel: View {
    let items: [Item]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: Metrics.heroSpacing) {
                ForEach(items, id: \.ref) { item in
                    HeroCard(item: item, banner: alone).containerRelativeFrame(.horizontal) { width, _ in cardWidth(in: width) }
                }
            }
            .scrollTargetLayout()
        }
        .contentMargins(.horizontal, Metrics.screenPadding, for: .scrollContent)
        .scrollTargetBehavior(.viewAligned)
        .scrollClipDisabled()
    }

    /// Fewer cards than columns (on tvOS, a single one) would leave the row half empty, so they share its width.
    private var alone: Bool { items.count < Metrics.heroColumns }

    /// Fills the columns, leaving room for the next card to peek in when there is one. The width is already
    /// inside the content margins.
    private func cardWidth(in width: CGFloat) -> CGFloat {
        let columns = alone ? items.count : Metrics.heroColumns
        let peek = items.count > columns ? Metrics.heroSpacing + Metrics.heroPeek : 0
        let gaps = CGFloat(columns - 1) * Metrics.heroSpacing + peek
        return (width - gaps) / CGFloat(columns)
    }
}

struct HeroCard: View {
    @Environment(AppModel.self) private var model
    let item: Item
    private var shown: Item { model.resuming(item) }
    /// Stretched across the row, so cropped cinema-wide to keep it off the bottom of the screen.
    var banner = false

    var body: some View {
        NavigationLink(value: item) {
            VStack(alignment: .leading, spacing: 10) {
                Artwork(item: item, style: .wide, corner: Metrics.heroCorner,
                        imageWidth: Metrics.heroImageWidth * (banner ? 2 : 1), aspect: banner ? 2.4 : nil)
                    .overlay { PlayGlyph() }
                    .playSource("hero-\(item.id)")
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.showTitle).font(.headline).foregroundStyle(.white)
                    Text(subtitle).font(.subheadline).foregroundStyle(Color.imbueSecondary)
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(.rect)
        }
        .cardButtonStyle()
        #if !os(tvOS)
        .overlay(alignment: .top) { playButton }
        #endif
        .offlineDimmed(item)
    }

    /// Touch plays straight from the glyph; a sibling of the link so VoiceOver reaches it and pressing it leaves the card be.
    private var playButton: some View {
        Color.clear
            .aspectRatio(CardStyle.wide.aspect, contentMode: .fit)
            .overlay {
                Button { model.play(item, source: "hero-\(item.id)") } label: {
                    Color.clear.frame(width: Metrics.playGlyph, height: Metrics.playGlyph).contentShape(.circle)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(shown.userData?.resumePosition == nil ? "Play" : "Resume")
            }
    }

    private var subtitle: String {
        [item.episodeTitle ?? item.yearText, shown.remainingText].compactMap { $0 }.joined(separator: " · ")
    }
}

/// A white ring with a play triangle, Infuse style.
private struct PlayGlyph: View {
    private let size = Metrics.playGlyph

    var body: some View {
        ZStack {
            Circle().fill(.black.opacity(0.25))
            Circle().strokeBorder(.white, lineWidth: size / 22)
            Image(systemName: "play.fill")
                .font(.system(size: size * 0.36, weight: .bold))
                .foregroundStyle(.white)
                .offset(x: size * 0.04)
        }
        .frame(width: size, height: size)
        .shadow(color: .black.opacity(0.35), radius: 8)
        .accessibilityHidden(true)
    }
}
