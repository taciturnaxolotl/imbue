import ServerKit
import SwiftUI

enum CardStyle {
    case poster, wide

    var aspect: CGFloat { self == .poster ? 2 / 3 : 16 / 9 }

    #if os(tvOS)
    var width: CGFloat { self == .poster ? 230 : 420 }
    static let corner: CGFloat = 20
    #else
    var width: CGFloat { self == .poster ? 104 : 250 }
    static let corner: CGFloat = 14
    #endif
}

extension Item {
    /// Landscape art: an episode's own still first, then thumbs and backdrops.
    var wideImageKinds: [ImageKind] {
        if type == .episode {
            return imageTags?["Primary"] != nil ? [.primary, .thumb, .backdrop] : [.thumb, .backdrop, .primary]
        }
        return [.backdrop, .thumb, .primary]
    }
}

/// Rounded artwork with the hairline border, unwatched corner and progress strip.
struct Artwork: View {
    let item: Item
    var style: CardStyle = .poster
    var corner: CGFloat = CardStyle.corner

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)
        Color.clear
            .aspectRatio(style.aspect, contentMode: .fit)
            .overlay {
                ItemImage(item: item, kinds: style == .poster ? [.primary] : item.wideImageKinds, width: style.width * 1.5)
            }
            .overlay(alignment: .topTrailing) {
                if item.isUnwatched { UnwatchedCorner() }
            }
            .overlay(alignment: .bottom) {
                if let fraction = item.playedFraction { ProgressStrip(fraction: fraction) }
            }
            .clipShape(shape)
            .overlay { shape.strokeBorder(.white.opacity(0.12), lineWidth: 0.5) }
            #if os(tvOS)
            .hoverEffect(.highlight)
            #endif
    }
}

struct UnwatchedCorner: View {
    #if os(tvOS)
    var size: CGFloat = 30
    #else
    var size: CGFloat = 18
    #endif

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

/// An inset capsule along the bottom of artwork showing how much has been watched.
struct ProgressStrip: View {
    let fraction: Double
    #if os(tvOS)
    var height: CGFloat = 8
    var inset: CGFloat = 14
    #else
    var height: CGFloat = 4
    var inset: CGFloat = 8
    #endif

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

/// A 2:3 poster with title and year underneath. `width` nil fills a grid cell.
struct PosterCard: View {
    let item: Item
    var width: CGFloat? = CardStyle.poster.width

    var body: some View {
        NavigationLink(value: item) {
            VStack(alignment: .leading, spacing: 6) {
                Artwork(item: item)
                CardCaption(title: title, subtitle: subtitle)
            }
            .frame(width: width)
            .contentShape(.rect)
        }
        .cardButtonStyle()
    }

    private var title: String { item.name }

    private var subtitle: String? {
        if item.type == .episode { return [item.seriesName, item.episodeLabel].compactMap { $0 }.joined(separator: " · ") }
        return item.yearText
    }
}

/// A 16:9 card for episodes and things in progress.
struct WideCard: View {
    let item: Item
    var width: CGFloat? = CardStyle.wide.width

    var body: some View {
        NavigationLink(value: item) {
            VStack(alignment: .leading, spacing: 6) {
                Artwork(item: item, style: .wide)
                CardCaption(title: item.seriesName ?? item.name, subtitle: subtitle)
            }
            .frame(width: width)
            .contentShape(.rect)
        }
        .cardButtonStyle()
    }

    private var subtitle: String? {
        if let label = item.episodeLabel { return "\(label) · \(item.name)" }
        return item.yearText
    }
}

struct CardCaption: View {
    let title: String
    let subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.subheadline.weight(.medium)).foregroundStyle(.white)
            Text(subtitle ?? " ").font(.footnote).foregroundStyle(Color.imbueSecondary)
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A titled horizontal row of cards with an optional "See All".
struct ItemShelf: View {
    let title: String
    let items: [Item]
    var style: CardStyle = .poster
    var destination: Shelf?

    var body: some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(title: title, destination: destination)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: style == .poster ? 12 : 14) {
                        ForEach(items) { item in
                            switch style {
                            case .poster: PosterCard(item: item)
                            case .wide: WideCard(item: item)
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
    }
}

/// Adaptive grid columns sized for the card style.
func gridColumns(_ style: CardStyle) -> [GridItem] {
    #if os(tvOS)
    let minimum = style.width
    let spacing: CGFloat = 48
    #else
    let minimum: CGFloat = style == .poster ? 100 : 160
    let spacing: CGFloat = 12
    #endif
    return [GridItem(.adaptive(minimum: minimum), spacing: spacing, alignment: .top)]
}
