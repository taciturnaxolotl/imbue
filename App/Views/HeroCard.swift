import ServerKit
import SwiftUI

/// The big swipeable Continue Watching cards at the top of Home.
struct HeroCarousel: View {
    let items: [Item]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 12) {
                ForEach(items) { item in
                    HeroCard(item: item)
                        .containerRelativeFrame(.horizontal) { width, _ in
                            #if os(tvOS)
                            (width - screenPadding * 2 - 48) / 2
                            #else
                            width - screenPadding * 2 - (items.count > 1 ? 24 : 0)
                            #endif
                        }
                }
            }
            .scrollTargetLayout()
        }
        .contentMargins(.horizontal, screenPadding, for: .scrollContent)
        .scrollTargetBehavior(.viewAligned)
        .scrollClipDisabled()
    }
}

struct HeroCard: View {
    @Environment(AppModel.self) private var model
    let item: Item

    #if os(tvOS)
    private let corner: CGFloat = 28
    #else
    private let corner: CGFloat = 24
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            #if os(tvOS)
            NavigationLink(value: item) {
                VStack(alignment: .leading, spacing: 10) {
                    art.overlay { PlayGlyph() }
                    caption
                }
            }
            .cardButtonStyle()
            #else
            NavigationLink(value: item) { art }
                .buttonStyle(.plain)
                .overlay {
                    Button { model.play(item) } label: { PlayGlyph() }
                        .buttonStyle(.plain)
                        .accessibilityLabel(item.userData?.resumePosition == nil ? "Play" : "Resume")
                }
            NavigationLink(value: item) { caption }
                .buttonStyle(.plain)
            #endif
        }
    }

    private var art: some View {
        let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)
        return Color.clear
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay { ItemImage(item: item, kinds: item.wideImageKinds, width: 900) }
            .overlay(alignment: .bottom) {
                if let fraction = item.playedFraction { ProgressStrip(fraction: fraction, height: 5, inset: corner * 0.6) }
            }
            .clipShape(shape)
            .overlay { shape.strokeBorder(.white.opacity(0.1), lineWidth: 0.5) }
            #if os(tvOS)
            .hoverEffect(.highlight)
            #endif
    }

    private var caption: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.headline).foregroundStyle(.white)
            Text(subtitle).font(.subheadline).foregroundStyle(Color.imbueSecondary)
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
    }

    private var title: String { item.seriesName ?? item.name }

    private var subtitle: String {
        var parts: [String] = []
        if let label = item.episodeLabel { parts += [label, item.name] } else if let year = item.yearText { parts.append(year) }
        if let runtime = item.runtime, let position = item.userData?.resumePosition, runtime > position {
            parts.append("\(formatRuntime(runtime - position)) left")
        }
        return parts.joined(separator: " · ")
    }
}

/// A white ring with a play triangle, Infuse style.
struct PlayGlyph: View {
    #if os(tvOS)
    private let size: CGFloat = 96
    #else
    private let size: CGFloat = 64
    #endif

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
        .contentShape(.circle)
    }
}
