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
                    ItemImage(item: item, kinds: artKinds, width: min(width, 1000))
                        .frame(width: width, height: max(geometry.size.height, width / artAspect) + stretch)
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
                        Text([item.episodeLabel, item.name].compactMap { $0 }.joined(separator: " · "))
                            .font(.title3.bold())
                            .multilineTextAlignment(.center)
                    }
                }
                .padding(.horizontal, Metrics.screenPadding + 16)
                .padding(.bottom, 4)
            }
    }

    /// Movies and shows use the portrait poster like Infuse; episodes their 16:9 still; tvOS is landscape.
    private var artKinds: [ImageKind] {
        #if os(tvOS)
        return [.backdrop, .primary]
        #else
        return item.type == .episode ? item.wideImageKinds : [.primary, .backdrop]
        #endif
    }

    private var artAspect: CGFloat {
        #if os(tvOS)
        16 / 9
        #else
        item.type == .episode || item.imageTags?["Primary"] == nil ? 16 / 9 : 2 / 3
        #endif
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
    @Environment(AppModel.self) private var model
    let item: Item

    private let size = Metrics.titleLogo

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
            ForEach(badges, id: \.self) { Text($0).fontWeight(.bold) }
        }
        .font(.subheadline)
        .foregroundStyle(Color.imbueSecondary)
        .lineLimit(1)
        .minimumScaleFactor(0.75)
    }
}

extension MediaSource {
    var videoStream: MediaStream? { streams(.video).first }

    var audioStream: MediaStream? {
        streams(.audio).first { $0.index == defaultAudioStreamIndex } ?? streams(.audio).first
    }

    /// "4K" or "HD" from the video stream's size.
    var resolutionLabel: String? {
        guard let height = videoStream?.height else { return nil }
        let width = videoStream?.width ?? 0
        if height >= 2000 || width >= 3800 { return "4K" }
        return height >= 700 || width >= 1260 ? "HD" : nil
    }

    var dynamicRangeLabel: String? {
        let range = videoStream?.videoRangeType ?? ""
        if range.contains("DOVI") { return "Dolby Vision" }
        if range.contains("HDR10Plus") { return "HDR10+" }
        if range.contains("HDR") { return "HDR" }
        return range.contains("HLG") ? "HLG" : nil
    }

    var immersiveAudioLabel: String? {
        let audio = streams(.audio)
        if audio.contains(where: { $0.audioSpatialFormat == "DolbyAtmos" || $0.describes("Atmos") }) { return "Atmos" }
        return audio.contains(where: { $0.audioSpatialFormat == "DTSX" || $0.describes("DTS:X") }) ? "DTS:X" : nil
    }

    /// Resolution, dynamic range and immersive audio, as the badges Infuse shows.
    var qualityBadges: [String] {
        [resolutionLabel, dynamicRangeLabel, immersiveAudioLabel].compactMap { $0 }
    }
}

private extension MediaStream {
    func describes(_ word: String) -> Bool {
        [title, displayTitle].contains { $0?.localizedCaseInsensitiveContains(word) == true }
    }
}
