#if os(iOS)
import ServerKit
import SwiftUI

/// Toolbar menu to pick where Play sends video: this device or any controllable Jellyfin client (such as an Apple TV).
struct RemoteTargetButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let remote = model.remote
        if !remote.sessions.isEmpty {
            let targeted = remote.targetSession != nil
            Menu {
                Button {
                    remote.selectTarget(nil)
                } label: {
                    Label("This Device", systemImage: targeted ? "iphone" : "checkmark")
                }
                Section("Play on") {
                    ForEach(remote.sessions) { session in
                        let selected = remote.targetSessionID == session.id
                        Button {
                            remote.selectTarget(session)
                        } label: {
                            Label(session.displayName, systemImage: selected ? "checkmark" : "tv")
                        }
                    }
                }
            } label: {
                Image(systemName: targeted ? "tv.fill" : "tv")
                    .foregroundStyle(targeted ? Color.imbueAccent : .primary)
            }
            .accessibilityLabel(targeted ? "Playing on \(remote.targetSession?.displayName ?? "TV")" : "Play on another device")
        }
    }
}

/// Content for the native iOS 26 `tabViewBottomAccessory` (and pre-26 fallback bar).
/// Mirrors Apple Music / Podcasts: thumbnail, title + device subtitle, single primary action.
struct RemoteAccessory: View {
    @Environment(AppModel.self) private var model
    let session: RemoteSession
    let open: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            thumbnail
                .frame(width: 44, height: 28)
                .clipShape(.rect(cornerRadius: 6))

            VStack(alignment: .leading, spacing: 1) {
                if let item = session.nowPlayingItem {
                    Text(item.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(session.displayName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else {
                    Text(session.displayName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text("Ready to play")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if session.isPlaying {
                Button {
                    model.remote.togglePlayPause(on: session)
                } label: {
                    Image(systemName: session.isPaused ? "play.fill" : "pause.fill")
                        .font(.title3)
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 36, height: 36)
                        .contentShape(.circle)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(session.isPaused ? "Play" : "Pause")
            } else {
                Button {
                    model.remote.selectTarget(nil)
                } label: {
                    Image(systemName: "xmark")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: 32)
                        .contentShape(.circle)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Disconnect")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .contentShape(.rect)
        .onTapGesture(perform: open)
    }

    @ViewBuilder
    private var thumbnail: some View {
        if let item = session.nowPlayingItem {
            ItemImage(item: item, kinds: item.wideImageKinds, width: 88)
        } else {
            ZStack {
                Color.white.opacity(0.08)
                Image(systemName: "tv.fill")
                    .font(.caption)
                    .foregroundStyle(Color.imbueAccent)
            }
        }
    }
}

/// Native-style Now Playing sheet for controlling a remote Jellyfin device (e.g. Apple TV).
struct RemoteSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let initialSessionID: String

    @State private var fullItem: Item?

    private var session: RemoteSession? {
        let remote = model.remote
        return remote.sessions.first { $0.id == initialSessionID } ?? remote.barSession
    }

    private var activeMediaSource: MediaSource? {
        let sources = fullItem?.mediaSources ?? session?.nowPlayingItem?.mediaSources ?? []
        if let id = session?.playState?.mediaSourceID, let match = sources.first(where: { $0.id == id }) {
            return match
        }
        return sources.first
    }

    var body: some View {
        Group {
            if let session {
                VStack(spacing: 24) {
                    header(for: session)

                    if let item = session.nowPlayingItem {
                        playingBody(item: item, session: session)
                    } else {
                        idleBody(session: session)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 20)
                .padding(.bottom, 28)
                .task(id: session.nowPlayingItem?.id) {
                    guard let id = session.nowPlayingItem?.id else {
                        fullItem = nil
                        return
                    }
                    fullItem = await model.remote.fetchItem(id)
                }
            } else {
                ContentUnavailableView("Device Disconnected", systemImage: "tv.slash",
                                       description: Text("No active remote playback session."))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .preferredColorScheme(.dark)
        .imbueTint()
    }

    private func header(for session: RemoteSession) -> some View {
        HStack {
            Label(session.displayName, systemImage: "tv.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            Spacer()
            if session.isPlaying {
                Button(role: .destructive) {
                    model.remote.stop(on: session)
                    dismiss()
                } label: {
                    Text("Stop")
                        .font(.subheadline.weight(.medium))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.red)
            }
        }
    }

    private func playingBody(item: Item, session: RemoteSession) -> some View {
        let remote = model.remote
        let audioTracks = activeMediaSource?.streams(.audio) ?? []
        let subtitleTracks = activeMediaSource?.streams(.subtitle) ?? []
        let activeAudio = session.playState?.audioStreamIndex
        let activeSub = session.playState?.subtitleStreamIndex
        let hasSubOn = activeSub != nil && activeSub != -1

        return VStack(spacing: 24) {
            ItemImage(item: item, kinds: item.wideImageKinds, width: 420)
                .aspectRatio(16 / 9, contentMode: .fit)
                .frame(maxHeight: 190)
                .clipShape(.rect(cornerRadius: 12))
                .shadow(color: .black.opacity(0.35), radius: 18, y: 10)
                .scaleEffect(session.isPaused ? 0.96 : 1)
                .animation(.spring(duration: 0.35, bounce: 0.2), value: session.isPaused)

            VStack(alignment: .leading, spacing: 3) {
                Text(item.name)
                    .font(.title3.bold())
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                if let byline = item.byline {
                    Text(byline)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            RemoteScrubber(session: session)

            HStack(spacing: 52) {
                Button {
                    remote.skip(by: -10, on: session)
                } label: {
                    Image(systemName: "gobackward.10")
                        .font(.title2.weight(.medium))
                        .frame(width: 48, height: 48)
                        .contentShape(.circle)
                }
                .disabled(!session.canSeek)
                .accessibilityLabel("Back 10 seconds")

                Button {
                    remote.togglePlayPause(on: session)
                } label: {
                    Image(systemName: session.isPaused ? "play.fill" : "pause.fill")
                        .font(.system(size: 36, weight: .semibold))
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 60, height: 60)
                        .contentShape(.circle)
                }
                .accessibilityLabel(session.isPaused ? "Play" : "Pause")

                Button {
                    remote.skip(by: 30, on: session)
                } label: {
                    Image(systemName: "goforward.30")
                        .font(.title2.weight(.medium))
                        .frame(width: 48, height: 48)
                        .contentShape(.circle)
                }
                .disabled(!session.canSeek)
                .accessibilityLabel("Forward 30 seconds")
            }
            .foregroundStyle(.primary)
            .buttonStyle(.plain)

            if !audioTracks.isEmpty || !subtitleTracks.isEmpty {
                HStack(spacing: 12) {
                    if !audioTracks.isEmpty {
                        Menu {
                            ForEach(audioTracks) { stream in
                                Button {
                                    remote.setAudioStream(index: stream.index, on: session)
                                } label: {
                                    if activeAudio == stream.index {
                                        Label(stream.label, systemImage: "checkmark")
                                    } else {
                                        Text(stream.label)
                                    }
                                }
                            }
                        } label: {
                            trackPill(title: "Audio", systemImage: "waveform", active: false)
                        }
                    }

                    if !subtitleTracks.isEmpty {
                        Menu {
                            Button {
                                remote.setSubtitleStream(index: nil, on: session)
                            } label: {
                                if !hasSubOn {
                                    Label("Off", systemImage: "checkmark")
                                } else {
                                    Text("Off")
                                }
                            }
                            ForEach(subtitleTracks) { stream in
                                Button {
                                    remote.setSubtitleStream(index: stream.index, on: session)
                                } label: {
                                    if activeSub == stream.index {
                                        Label(stream.label, systemImage: "checkmark")
                                    } else {
                                        Text(stream.label)
                                    }
                                }
                            }
                        } label: {
                            trackPill(title: "Subtitles",
                                      systemImage: hasSubOn ? "captions.bubble.fill" : "captions.bubble",
                                      active: hasSubOn)
                        }
                    }
                }
            }
        }
    }

    private func trackPill(title: String, systemImage: String, active: Bool) -> some View {
        Label(title, systemImage: systemImage)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(active ? Color.imbueAccent : .primary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .chromeGlass(in: .capsule)
    }

    private func idleBody(session: RemoteSession) -> some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "tv")
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(.secondary)
            Text("Nothing playing on \(session.displayName)")
                .font(.headline)
            Text("Tap Play on any movie or episode in imbue to start it on this device.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Spacer()
        }
    }
}

/// Apple Music / AVKit style capsule scrubber: thin track that thickens while dragged and seeks on release.
private struct RemoteScrubber: View {
    @Environment(AppModel.self) private var model
    let session: RemoteSession
    @State private var drag: (start: Double, target: Double)?
    @State private var width: CGFloat = 1

    var body: some View {
        TimelineView(.periodic(from: .now, by: session.isPaused ? 60 : 1)) { context in
            let duration = max(session.duration, 1)
            let live = model.remote.estimatedPosition(for: session, at: context.date)
            let shown = drag?.target ?? live
            let fraction = min(max(shown / duration, 0), 1)

            VStack(spacing: 6) {
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.22))
                        Capsule().fill(.white).frame(width: geometry.size.width * fraction)
                    }
                    .frame(height: drag != nil ? 10 : 5)
                    .frame(maxHeight: .infinity)
                }
                .frame(height: 28)
                .contentShape(.rect)
                .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = max($0, 1) }
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { change in
                            guard session.canSeek, session.duration > 0 else { return }
                            let start = drag?.start ?? live
                            let target = min(max(start + change.translation.width / width * duration, 0), duration)
                            drag = (start, target)
                        }
                        .onEnded { _ in
                            defer { drag = nil }
                            guard let drag, drag.target != drag.start else { return }
                            model.remote.seek(to: drag.target, on: session)
                        }
                )
                .animation(.spring(duration: 0.25), value: drag == nil)

                HStack {
                    Text(formatClock(shown, padsHours: false))
                    Spacer()
                    Text("-" + formatClock(max(0, duration - shown), padsHours: false))
                }
                .font(.caption.monospacedDigit().weight(.medium))
                .foregroundStyle(.secondary)
            }
        }
    }
}
#endif
