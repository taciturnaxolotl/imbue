import AVFoundation
import Foundation
import MediaPlayer
import ServerKit

/// What Control Center, the lock screen and AVKit's info panel show for an item. The engine takes
/// title and artwork from the metadata items on every route; the info dictionary only adds the line under the title.
enum NowPlaying {
    static func metadata(for item: Item, artwork: Data?) -> [AVMetadataItem] {
        func entry(_ identifier: AVMetadataIdentifier, _ value: (any NSCopying & NSObjectProtocol)?, dataType: CFString? = nil) -> AVMetadataItem? {
            guard let value else { return nil }
            let entry = AVMutableMetadataItem()
            entry.identifier = identifier
            entry.value = value
            entry.extendedLanguageTag = "und"
            if let dataType { entry.dataType = dataType as String }
            return entry
        }
        return [
            entry(.commonIdentifierTitle, item.name as NSString),
            entry(.iTunesMetadataTrackSubTitle, subtitle(item) as NSString?),
            entry(.commonIdentifierDescription, item.overview as NSString?),
            entry(.quickTimeMetadataGenre, item.genres?.first as NSString?),
            entry(.iTunesMetadataContentRating, item.officialRating as NSString?),
            entry(.quickTimeMetadataYear, item.productionYear.map { NSNumber(value: $0) }),
            entry(.commonIdentifierArtwork, artwork as NSData?, dataType: kCMMetadataBaseDataType_JPEG),
        ].compactMap { $0 }
    }

    static func info(for item: Item) -> [String: Any] {
        subtitle(item).map { [MPMediaItemPropertyArtist: $0] } ?? [:]
    }

    /// Episodes lead with their own name, under the show and episode number, as Apple's TV app does.
    static func subtitle(_ item: Item) -> String? {
        guard let series = item.seriesName else { return item.productionYear.map(String.init) }
        return [series, item.episodeLabel].compactMap { $0 }.joined(separator: " · ")
    }

    static func artwork(for item: Item, from client: JellyfinClient) async -> Data? {
        guard let url = client.imageURL(item, kind: .primary, maxWidth: 800) else { return nil }
        return try? await URLSession.shared.data(from: url).0
    }
}
