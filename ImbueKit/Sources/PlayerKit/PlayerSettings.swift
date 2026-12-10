import Foundation
import ServerKit

/// The viewer's playback choices. Track languages are not here: Jellyfin already picks default
/// audio and subtitle streams from the user's server profile, so the server stays the one place
/// those live.
public struct PlayerSettings: Codable, Sendable, Equatable {
    /// What to do when playback enters an intro, recap, credits or similar segment the server marked.
    public enum SegmentSkipping: String, Codable, Sendable {
        /// Offer a skip button.
        case ask
        /// Skip each segment once on entering it, unless the viewer went back into it.
        case automatic
        case never
    }

    /// Auto direct plays when the link carries the file and transcodes to fit it otherwise.
    public var streamingQuality: StreamingQuality = .auto
    public var segmentSkipping = SegmentSkipping.ask
    /// FLAC up to 7.1 for TrueHD / DTS-HD instead of the E-AC-3 bridge. Needs a sink that takes multichannel PCM.
    public var losslessAudio = false
    /// Convert Dolby Vision Profile 7 to 8.1. Off presents the HDR10 base layer.
    public var convertDolbyVisionProfile7 = true
    public var subtitleScale = 1.0
    /// Opacity of picture subtitles while the display is in HDR, so their white stays off peak brightness.
    public var hdrBitmapSubtitleOpacity = 0.8
    public var showsDiagnostics = false

    public init() {}

    private static let key = "playerSettings"

    /// Saved values over the defaults, so a setting added since the last save doesn't reset the rest.
    public static func load(from defaults: UserDefaults = .standard) -> PlayerSettings {
        guard let data = defaults.data(forKey: key),
              let saved = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let fresh = try? JSONSerialization.jsonObject(with: JSONEncoder().encode(PlayerSettings())) as? [String: Any],
              let merged = try? JSONSerialization.data(withJSONObject: fresh.merging(saved) { $1 }) else { return PlayerSettings() }
        return (try? JSONDecoder().decode(PlayerSettings.self, from: merged)) ?? PlayerSettings()
    }

    public func save(to defaults: UserDefaults = .standard) {
        defaults.set(try? JSONEncoder().encode(self), forKey: Self.key)
    }
}
