import ServerKit
import SwiftUI

/// Full-bleed art fading to black, with the title logo over its lower edge.
struct DetailHeader: View {
    let item: Item
    /// How far the scroll view is pulled past the top, so the art stretches instead of leaving a gap.
    var stretch: CGFloat = 0

    var body: some View {
        Color.clear
            .containerRelativeFrame(.vertical) { height, _ in height * fraction }
            .frame(maxWidth: .infinity)
            .overlay {
                ItemImage(item: item, kinds: artKinds, width: 1600)
                    .frame(height: nil)
                    .padding(.top, -stretch)
            }
            .clipped()
            .overlay {
                LinearGradient(stops: [
                    .init(color: .black.opacity(0.45), location: 0),
                    .init(color: .clear, location: 0.22),
                    .init(color: .clear, location: 0.5),
                    .init(color: .black.opacity(0.7), location: 0.8),
                    .init(color: .black, location: 1),
                ], startPoint: .top, endPoint: .bottom)
            }
            .overlay(alignment: .bottom) {
                VStack(spacing: 10) {
                    TitleLogo(item: item)
                    if item.type == .episode {
                        Text([item.episodeLabel, item.name].compactMap { $0 }.joined(separator: " · "))
                            .font(.title3.bold())
                            .multilineTextAlignment(.center)
                    }
                }
                .padding(.horizontal, screenPadding + 16)
                .padding(.bottom, 4)
            }
    }

    private var fraction: CGFloat {
        #if os(tvOS)
        0.62
        #else
        0.56
        #endif
    }

    private var artKinds: [ImageKind] {
        if item.type == .episode, item.imageTags?["Primary"] != nil { return [.primary, .backdrop] }
        return [.backdrop, .primary]
    }
}

/// The title's logo art, or bold text when the server has none.
struct TitleLogo: View {
    @Environment(AppModel.self) private var model
    let item: Item

    #if os(tvOS)
    private let size = CGSize(width: 560, height: 200)
    #else
    private let size = CGSize(width: 280, height: 110)
    #endif

    var body: some View {
        let url = model.client?.imageURL(item, kind: .logo, maxWidth: Int(size.width * 2))
        AsyncImage(url: url) { phase in
            if let image = phase.image {
                image.resizable().scaledToFit()
                    .frame(maxWidth: size.width, maxHeight: size.height)
                    .shadow(color: .black.opacity(0.5), radius: 12)
            } else if url == nil || phase.error != nil {
                Text(item.seriesName ?? item.name)
                    .font(.largeTitle.bold())
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .minimumScaleFactor(0.6)
                    .shadow(color: .black.opacity(0.5), radius: 8)
            } else {
                Color.clear.frame(width: size.width, height: size.height * 0.6)
            }
        }
        .accessibilityLabel(item.seriesName ?? item.name)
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
            ForEach(badges, id: \.self) { Text($0).fontWeight(.semibold) }
        }
        .font(.subheadline)
        .foregroundStyle(Color.imbueSecondary)
        .lineLimit(1)
        .minimumScaleFactor(0.75)
    }
}

extension MediaSource {
    /// Resolution, dynamic range and immersive audio, as the badges Infuse shows.
    var qualityBadges: [String] {
        var badges: [String] = []
        let video = streams(.video).first
        if let height = video?.height {
            let width = video?.width ?? 0
            if height >= 2000 || width >= 3800 {
                badges.append("4K")
            } else if height >= 700 || width >= 1260 {
                badges.append("HD")
            }
        }
        let range = video?.videoRangeType ?? ""
        if range.contains("DOVI") {
            badges.append("Dolby Vision")
        } else if range.contains("HDR10Plus") {
            badges.append("HDR10+")
        } else if range.contains("HDR") {
            badges.append("HDR")
        } else if range.contains("HLG") {
            badges.append("HLG")
        }
        let audio = streams(.audio)
        if audio.contains(where: { $0.audioSpatialFormat == "DolbyAtmos" || $0.describes("Atmos") }) {
            badges.append("Atmos")
        } else if audio.contains(where: { $0.audioSpatialFormat == "DTSX" || $0.describes("DTS:X") }) {
            badges.append("DTS:X")
        }
        return badges
    }
}

private extension MediaStream {
    func describes(_ word: String) -> Bool {
        [title, displayTitle].contains { $0?.localizedCaseInsensitiveContains(word) == true }
    }
}
