#if os(tvOS)
import AVKit
import AetherEngine
import Combine
import PlayerKit
import SwiftUI

/// Apple's own player screen for the AVPlayer routes: system scrubber with thumbnails, track menus,
/// subtitles, PiP, AirPlay and the tvOS info panel. Lives in the root hierarchy as a zero-size view and
/// presents AVKit's controller itself from the window's top-most controller, with nothing of ours
/// underneath, so its own swipe-to-dismiss and rotation behave as they do in Apple's apps. The
/// controller follows the engine's AVPlayer across reloads; only a close by the viewer ends playback.
/// On tvOS it adds a Skip action over marked segments, and track menus where AVKit's own can't switch.
struct SystemPlayer: UIViewControllerRepresentable {
    @Environment(AppModel.self) private var model
    let engine: AetherEngine
    let isActive: Bool
    @Binding var speed: Float
    let onClose: () -> Void

    func makeUIViewController(context: Context) -> Presenter {
        Presenter(controller: Controller(engine: engine, model: model, speed: $speed, onClose: onClose))
    }

    func updateUIViewController(_ presenter: Presenter, context: Context) {
        presenter.isActive = isActive
    }

    final class Presenter: UIViewController {
        let controller: Controller
        /// Set only when a present had to wait for the window; a later appearance (such as the one
        /// after AVKit's own swipe-to-dismiss) must not bring the player back.
        private var presentPending = false
        var isActive = false { didSet { update() } }

        init(controller: Controller) {
            self.controller = controller
            super.init(nibName: nil, bundle: nil)
            controller.presenter = self
        }

        required init?(coder: NSCoder) { fatalError() }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            if presentPending { present() }
        }

        /// Brings the screen in line with `isActive`. A PiP window keeps it away, and calls this again once it is gone.
        func update() {
            if isActive {
                if !controller.engine.pictureInPictureActive { present() }
            } else {
                presentPending = false
                if controller.presentingViewController != nil { controller.leave() }
            }
        }

        func present(completion: (() -> Void)? = nil) {
            guard controller.presentingViewController == nil else { return completion?() ?? () }
            guard let root = view.window?.rootViewController else {
                presentPending = true
                return completion?() ?? ()
            }
            presentPending = false
            var top = root
            while let next = top.presentedViewController { top = next }
            controller.prepareToPresent()
            top.present(controller, animated: true, completion: completion)
        }
    }

    final class Controller: AVPlayerViewController, @preconcurrency AVPlayerViewControllerDelegate {
        let engine: AetherEngine
        private let model: AppModel
        private let speed: Binding<Float>
        private let onClose: () -> Void
        weak var presenter: Presenter?
        private var leaving = false
        /// The player the PiP window opened on. The engine keeps one across a playback's reloads and builds another for the next.
        private weak var windowed: AVPlayer?
        private var subscriptions: Set<AnyCancellable> = []

        init(engine: AetherEngine, model: AppModel, speed: Binding<Float>, onClose: @escaping () -> Void) {
            self.engine = engine
            self.model = model
            self.speed = speed
            self.onClose = onClose
            super.init(nibName: nil, bundle: nil)
            modalPresentationStyle = .fullScreen
            delegate = self
            appliesPreferredDisplayCriteriaAutomatically = false
            track { $0.contextualActions = $0.skipActions() }
            track { controller in
                controller.transportBarCustomMenuItems = controller.trackMenus()
                // AVKit lists what it finds in a transcode too, down to captions that aren't there, even when we have none to offer.
                controller.allowedSubtitleOptionLanguages = controller.model.player.tracksAreOurs ? [] : nil
            }
            track { controller in
                if !controller.model.player.isActive, controller.presentingViewController != nil {
                    controller.leave()
                }
            }
            engine.$currentAVPlayer.sink { [weak self] player in
                self?.player = player
            }.store(in: &subscriptions)
            // AVKit's speed menu only writes `defaultRate`, which a load writes too, but never with a picture up.
            // The engine is told as well, or its next load would go back to the speed it last knew.
            engine.$currentAVPlayer
                .map { $0.publisher.flatMap { $0.publisher(for: \.defaultRate, options: .new) } }
                .switchToLatest()
                .receive(on: DispatchQueue.main)
                .sink { [weak self] rate in
                    guard let self, self.engine.hasFirstFrameReadyForDisplay, rate != self.speed.wrappedValue else { return }
                    self.speed.wrappedValue = rate
                    self.engine.setRate(rate)
                }.store(in: &subscriptions)
            // AVKit's scrubber fell to 0 with the released video; attached afresh, it reads the restored one's position.
            engine.$hasFirstFrameReadyForDisplay.removeDuplicates().filter { $0 }.receive(on: DispatchQueue.main).sink { [weak self] _ in
                guard let self, self.model.player.restoredPosition != nil else { return }
                self.player = nil
                self.player = self.engine.currentAVPlayer
            }.store(in: &subscriptions)
        }

        required init?(coder: NSCoder) { fatalError() }

        override func viewDidLoad() {
            super.viewDidLoad()
            let cover = UIHostingController(rootView: PlayerCover(engine: engine).environment(model))
            cover.view.backgroundColor = .clear
            cover.view.frame = contentOverlayView?.bounds ?? .zero
            cover.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            addChild(cover)
            contentOverlayView?.addSubview(cover.view)
            cover.didMove(toParent: self)
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            EngineLog.emit("[imbue] system player on screen", category: .engine)
        }

        func prepareToPresent() { leaving = false }

        /// Off screen without ending playback: playback is over already, or moved to the software route.
        func leave() {
            leaving = true
            (presentingViewController ?? self).dismiss(animated: true)
        }

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            // PiP also takes the controller off screen; only the viewer's close ends playback.
            if isBeingDismissed, !leaving, !engine.pictureInPictureActive { onClose() }
        }

        /// Play from a paused scrubber seeks to it, so one still at 0 after a restore would start the video over.
        func playerViewController(_ controller: AVPlayerViewController, timeToSeekAfterUserNavigatedFrom oldTime: CMTime, to targetTime: CMTime) -> CMTime {
            let restored = model.player.restoredPosition
            EngineLog.emit("[imbue] navigated \(oldTime.seconds)s to \(targetTime.seconds)s, restored at \(restored ?? -1)s", category: .engine)
            guard let restored, targetTime.seconds < 1 else { return targetTime }
            return CMTime(seconds: restored, preferredTimescale: 600)
        }

        /// Applies `update` now, and again each time the observable state it read changes.
        private func track(_ update: @escaping @MainActor (Controller) -> Void) {
            withObservationTracking { update(self) } onChange: { [weak self] in
                Task { @MainActor in self?.track(update) }
            }
        }

        private func skipActions() -> [UIAction] {
            let model = model
            guard model.settings.segmentSkipping == .ask, let segment = model.player.skippableSegment else { return [] }
            return [UIAction(title: model.skipTitle(for: segment), image: UIImage(systemName: "forward.end.fill")) { _ in model.skip(segment) }]
        }

        /// Our own menus where AVKit's can't switch tracks; picks go through the player, which renegotiates a transcode.
        private func trackMenus() -> [UIMenuElement] {
            let player = model.player
            guard player.tracksAreOurs, let plan = player.plan else { return [] }
            func pick(_ title: String, _ on: Bool, _ select: @escaping () -> Void) -> UIAction {
                UIAction(title: title, state: on ? .on : .off) { _ in select() }
            }
            var menus: [UIMenuElement] = []
            let audio = plan.mediaSource.streams(.audio)
            if audio.count > 1 {
                menus.append(UIMenu(title: "Audio", image: UIImage(systemName: "waveform"), children: audio.map { stream in
                    pick(stream.label, stream.id == player.audioStream?.id) { player.select(audio: stream) }
                }))
            }
            if !plan.subtitles.isEmpty {
                let off = pick("Off", player.subtitleStream == nil) { player.select(subtitle: nil) }
                menus.append(UIMenu(title: "Subtitles", image: UIImage(systemName: "captions.bubble"), children: [off] + plan.subtitles.map { stream in
                    pick(stream.label, stream.id == player.subtitleStream?.id) { player.select(subtitle: stream) }
                }))
            }
            return menus
        }

        func playerViewControllerWillStartPictureInPicture(_ controller: AVPlayerViewController) {
            windowed = engine.currentAVPlayer
            engine.pictureInPictureActive = true
        }

        func playerViewControllerDidStopPictureInPicture(_ controller: AVPlayerViewController) {
            engine.pictureInPictureActive = false
            guard presentingViewController == nil else { return }
            // Closed from the PiP window itself, unless its playback had already gone and taken the window with it:
            // then whatever plays now was waiting for the screen.
            if let windowed, windowed === engine.currentAVPlayer { onClose() } else { presenter?.update() }
        }

        func playerViewController(_ controller: AVPlayerViewController, failedToStartPictureInPictureWithError error: any Error) {
            engine.pictureInPictureActive = false
            presenter?.update()
        }

        func playerViewController(_ controller: AVPlayerViewController,
                                  restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completion: @escaping (Bool) -> Void) {
            guard let presenter, presenter.isActive else { return completion(false) }
            presenter.present { completion(true) }
        }
    }
}

/// A spinner over the picture until AVKit has a player to take over, since negotiating and probing
/// can take a moment on a slow link. Steps aside as soon as `currentAVPlayer` exists so AVKit's own
/// loading indicator never stacks with ours. After that it draws the subtitles when AVKit was given no
/// tracks, and speaks up while a picked one loads.
private struct PlayerCover: View {
    @Environment(AppModel.self) private var model
    @ObservedObject var engine: AetherEngine

    var body: some View {
        ZStack(alignment: .bottom) {
            // Holds the stack to the whole screen, whatever else is showing.
            Color.clear
            // The engine only hands over cues that AVPlayer isn't drawing itself.
            if model.player.tracksAreOurs {
                SubtitleOverlay(engine: engine, settings: model.settings).ignoresSafeArea()
            }
            if engine.currentAVPlayer == nil && !engine.hasFirstFrameReadyForDisplay {
                ProgressView().controlSize(.large).tint(.white).frame(maxHeight: .infinity)
            }
            SubtitlesLoading(engine: engine).padding(.bottom, 60)
        }
    }
}
#endif
