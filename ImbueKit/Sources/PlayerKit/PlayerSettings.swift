import Foundation
import ServerKit

/// The viewer's playback choices. Track languages are not here: Jellyfin already picks default
/// audio and subtitle streams from the user's server profile, so the server stays the one place
/// those live.
public struct PlayerSettings: Codable, Sendable, Equatable {
    /// Auto direct plays when the link carries the file and transcodes to fit it otherwise.
    public var streamingQuality: StreamingQuality = .auto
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

    public static func load(from defaults: UserDefaults = .standard) -> PlayerSettings {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(PlayerSettings.self, from: $0) } ?? PlayerSettings()
    }

    public func save(to defaults: UserDefaults = .standard) {
        defaults.set(try? JSONEncoder().encode(self), forKey: Self.key)
    }
}
