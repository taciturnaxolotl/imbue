import AetherEngine
import ServerKit

@MainActor
extension PlaybackPlan {
    /// The engine's track id for a Jellyfin stream, or nil where the engine never sees it as that stream:
    /// only a new transcode changes it, not delivered, not in this plan, or audio on a transcode, whose ids the engine makes up.
    func engineTrackID(for stream: MediaStream) -> Int? {
        switch stream.type {
        case .audio:
            delivery == .directPlay ? containerIndex(of: stream.index) : nil
        case .subtitle:
            switch route(of: stream) {
            case .embedded(let index): index
            case .sidecar(let ordinal): AetherEngine.externalSubtitleTrackIDBase + ordinal
            case .renegotiate, nil: nil
            }
        default:
            nil
        }
    }

    /// The Jellyfin stream behind an engine track id.
    func stream(_ kind: MediaStream.Kind, engineID: Int) -> MediaStream? {
        mediaSource.streams(kind).first { engineTrackID(for: $0) == engineID }
    }
}
