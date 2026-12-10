import ServerKit
import SwiftUI

/// Full-bleed art pinned to the top and fading into the page, with the title logo over its lower edge.
struct DetailHeader: View {
    let item: Item
    /// How far the scroll view is pulled past the top, so the art stretches instead of leaving a gap.
    var stretch: CGFloat = 0

    var body: some View {
        Color.clear
            .containerRelativeFrame(.vertical) { height, _ in height * Metrics.headerFraction }
            .frame(maxWidth: .infinity)
            .overlay(alignment: .top) {
                GeometryReader { geometry in
                    let width = geometry.size.width
                    ItemImage(item: item, kinds: art.kinds, width: min(width, Metrics.headerImageMaxWidth))
                        .frame(width: width, height: max(geometry.size.height, width / art.aspect) + stretch)
                        .offset(y: -stretch)
                }
            }
            .clipShape(OpenTop())
            .overlay {
                LinearGradient(stops: [
                    .init(color: .black.opacity(0.35), location: 0),
                    .init(color: .clear, location: 0.18),
                    .init(color: .clear, location: 0.45),
                    .init(color: .imbueBackground.opacity(0.75), location: 0.78),
                    .init(color: .imbueBackground, location: 1),
                ], startPoint: .top, endPoint: .bottom)
            }
            .overlay(alignment: .bottom) {
                VStack(spacing: 10) {
                    TitleLogo(item: item)
                    if item.type == .episode {
                        Text(item.episodeTitle ?? item.name)
                            .font(.title3.bold())
                            .multilineTextAlignment(.center)
                    }
                }
                .padding(.horizontal, Metrics.screenPadding + 16)
                .padding(.bottom, 4)
            }
    }

    /// Phones head movies and shows with the poster like Infuse, episodes with their still; a TV uses the backdrop.
    private var art: (kinds: [ImageKind], aspect: CGFloat) {
        guard Platform.headerPrefersPoster else { return ([.backdrop, .primary], 16 / 9) }
        if item.type == .episode { return (item.wideImageKinds, 16 / 9) }
        return item.hasImage(.primary) ? ([.primary], 2 / 3) : ([.backdrop], 16 / 9)
    }
}

/// Clips the sides and bottom but lets stretched art spill upward into the overscroll.
private struct OpenTop: Shape {
    func path(in rect: CGRect) -> Path {
        Path(CGRect(x: rect.minX, y: rect.minY - 2000, width: rect.width, height: rect.height + 2000))
    }
}

/// The title's logo art, or bold text when the server has none.
struct TitleLogo: View {
    @Environment(\.client) private var client
    let item: Item

    private let size = Metrics.titleLogo

    var body: some View {
        let url = client.imageURL(item, kind: .logo, maxWidth: Int(size.width * 2))
        AsyncImage(url: url) { phase in
            if let image = phase.image {
                image.resizable().scaledToFit()
                    .frame(maxWidth: size.width, maxHeight: size.height)
                    .shadow(color: .black.opacity(0.5), radius: 12)
            } else if url == nil || phase.error != nil {
                Text(item.showTitle)
                    .font(.largeTitle.bold())
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .minimumScaleFactor(0.6)
                    .shadow(color: .black.opacity(0.5), radius: 8)
            } else {
                Color.clear.frame(width: size.width, height: size.height * 0.6)
            }
        }
        .accessibilityLabel(item.showTitle)
    }
}

/// "2 hr 4 min   2019   [PG-13]   4K   Dolby Vision   Atmos"
struct MetadataRow: View {
    let item: Item

    var body: some View {
        let badges = item.mediaSources?.first?.qualityBadges ?? []
        HStack(spacing: 14) {
            if item.type == .series, let seasons = item.childCount, seasons > 0 {
                Text(seasons == 1 ? "1 Season" : "\(seasons) Seasons")
            } else if let runtime = item.runtime {
                Text(formatRuntime(runtime))
            }
            if let year = item.yearText { Text(year) }
            if let rating = item.officialRating {
                Text(rating)
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(Color.imbueSecondary, lineWidth: 1) }
            }
            ForEach(badges, id: \.self) { Text($0).fontWeight(.bold) }
        }
        .font(.subheadline)
        .foregroundStyle(Color.imbueSecondary)
        .lineLimit(1)
        .minimumScaleFactor(0.75)
    }
}
