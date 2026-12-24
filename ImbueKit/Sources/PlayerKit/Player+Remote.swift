import Foundation
import ServerKit

/// What another Jellyfin client asks of the playback here.
extension Player {
    public func handle(_ command: PlaystateCommand, seekPosition: TimeInterval?) {
        guard isActive else { return }
        switch command {
        case .stop: stop()
        case .pause: if engine.state == .playing { engine.togglePlayPause() }
        case .unpause: if engine.state == .paused { engine.togglePlayPause() }
        case .playPause: engine.togglePlayPause()
        case .seek: if let seekPosition { Task { await seek(to: seekPosition) } }
        case .rewind: skip(by: -10)
        case .fastForward: skip(by: 30)
        case .nextTrack, .previousTrack: break
        }
    }

    public func handle(_ command: RemoteGeneralCommand) {
        guard let plan else { return }
        switch command {
        case .setAudioStreamIndex(let index):
            if let stream = plan.mediaSource.streams(.audio).first(where: { $0.index == index }) { select(audio: stream) }
        case .setSubtitleStreamIndex(let index):
            if index < 0 {
                select(subtitle: nil)
            } else if let stream = plan.subtitles.first(where: { $0.index == index }) {
                select(subtitle: stream)
            }
        }
    }
}
