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
    let onClose: () -> Void

    func makeUIViewController(context: Context) -> Presenter {
        Presenter(controller: Controller(engine: engine, model: model, onClose: onClose))
    }

    func updateUIViewController(_ presenter: Presenter, context: Context) {
        presenter.setActive(isActive)
    }

    final class Presenter: UIViewController {
        let controller: Controller
        /// Set only when a present had to wait for the window; a later appearance (such as the one
        /// after AVKit's own swipe-to-dismiss) must not bring the player back.
        private var presentPending = false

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

        func setActive(_ active: Bool) {
            if active { present() } else {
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
        private let engine: AetherEngine
        private let model: AppModel
        private let onClose: () -> Void
        weak var presenter: Presenter?
        private var leaving = false
        private var subscriptions: Set<AnyCancellable> = []

        init(engine: AetherEngine, model: AppModel, onClose: @escaping () -> Void) {
            self.engine = engine
            self.model = model
            self.onClose = onClose
            super.init(nibName: nil, bundle: nil)
            modalPresentationStyle = .fullScreen
            delegate = self
            #if os(tvOS)
            appliesPreferredDisplayCriteriaAutomatically = false
            track { $0.contextualActions = $0.skipActions() }
            track { $0.transportBarCustomMenuItems = $0.trackMenus() }
            #endif
            engine.$currentAVPlayer.sink { [weak self] player in
                self?.player = player
            }.store(in: &subscriptions)
        }

        required init?(coder: NSCoder) { fatalError() }

        override func viewDidLoad() {
            super.viewDidLoad()
            let cover = UIHostingController(rootView: LoadingCover(engine: engine))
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
            dismiss(animated: false)
        }

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            // PiP also takes the controller off screen; only the viewer's close ends playback.
            if isBeingDismissed, !leaving, !engine.pictureInPictureActive { onClose() }
        }

        #if os(iOS)
        func playerViewControllerShouldAutomaticallyDismissAtPictureInPictureStart(_ controller: AVPlayerViewController) -> Bool {
            false
        }
        #endif

        #if os(tvOS)
        /// Applies `update` now, and again each time the observable state it read changes.
        private func track(_ update: @escaping @MainActor (Controller) -> Void) {
            withObservationTracking { update(self) } onChange: { [weak self] in
                Task { @MainActor in self?.track(update) }
            }
        }

        private func skipActions() -> [UIAction] {
            let player = model.player
            guard model.settings.segmentSkipping == .ask, let segment = player.skippableSegment else { return [] }
            return [UIAction(title: segment.skipTitle, image: UIImage(systemName: "forward.end.fill")) { _ in player.skipSegment() }]
        }

        /// AVKit's menus switch a direct play's tracks itself, but a transcode carries one audio track and only
        /// the subtitles the server sent as files, so there the picks go through a renegotiation.
        private func trackMenus() -> [UIMenuElement] {
            let player = model.player
            guard let plan = player.plan, plan.delivery != .directPlay else { return [] }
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
        #endif

        func playerViewControllerWillStartPictureInPicture(_ controller: AVPlayerViewController) {
            engine.pictureInPictureActive = true
        }

        func playerViewControllerDidStopPictureInPicture(_ controller: AVPlayerViewController) {
            engine.pictureInPictureActive = false
            // Closed from the PiP window itself, without coming back to the full screen.
            if presentingViewController == nil { onClose() }
        }

        func playerViewController(_ controller: AVPlayerViewController, failedToStartPictureInPictureWithError error: any Error) {
            engine.pictureInPictureActive = false
        }

        func playerViewController(_ controller: AVPlayerViewController,
                                  restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completion: @escaping (Bool) -> Void) {
            guard let presenter else { return completion(false) }
            presenter.present { completion(true) }
        }
    }
}

/// A spinner over the picture until the first frame is up, since a load can take a while on a slow link.
/// It covers the wait before AVKit has a player, and steps aside while AVKit shows its own.
private struct LoadingCover: View {
    @ObservedObject var engine: AetherEngine
    @State private var systemSpinner = false

    var body: some View {
        Group {
            if !engine.hasFirstFrameReadyForDisplay && !systemSpinner {
                ProgressView().controlSize(.large).tint(.white)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onReceive(waiting) { systemSpinner = $0 }
    }

    private var waiting: AnyPublisher<Bool, Never> {
        engine.$currentAVPlayer
            .map { player in
                player?.publisher(for: \.timeControlStatus).map { $0 == .waitingToPlayAtSpecifiedRate }.eraseToAnyPublisher()
                    ?? Just(false).eraseToAnyPublisher()
            }
            .switchToLatest()
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .eraseToAnyPublisher()
    }
}
