import AVKit
import AetherEngine
import SwiftUI

/// Apple's own player screen for the native route: system scrubber with thumbnails, track menus,
/// subtitles, PiP, AirPlay and the tvOS info panel. Presented modally so it keeps its own close
/// control; dismissing it ends playback. Subtitles are the engine's native renditions, drawn by AVKit.
struct SystemPlayer: UIViewControllerRepresentable {
    let engine: AetherEngine
    let player: AVPlayer
    let onClose: () -> Void

    func makeUIViewController(context: Context) -> Presenter {
        Presenter()
    }

    func updateUIViewController(_ presenter: Presenter, context: Context) {
        presenter.show(player: player, engine: engine, onClose: onClose)
    }

    final class Presenter: UIViewController {
        private var controller: Controller?
        private var pending: (() -> Void)?

        func show(player: AVPlayer, engine: AetherEngine, onClose: @escaping () -> Void) {
            if let controller {
                if controller.player !== player { controller.player = player }
                return
            }
            let controller = Controller()
            controller.player = player
            controller.engine = engine
            controller.onClose = onClose
            controller.modalPresentationStyle = .fullScreen
            #if os(tvOS)
            controller.appliesPreferredDisplayCriteriaAutomatically = false
            #endif
            self.controller = controller
            engine.setNativeSubtitleRendering(engine.isSubtitleActive)
            pending = { [weak self] in self?.present(controller, animated: false) }
            if view.window != nil { presentPending() }
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            presentPending()
        }

        private func presentPending() {
            pending?()
            pending = nil
        }
    }

    final class Controller: AVPlayerViewController, @preconcurrency AVPlayerViewControllerDelegate {
        weak var engine: AetherEngine?
        var onClose: (() -> Void)?

        override func viewDidLoad() {
            super.viewDidLoad()
            delegate = self
        }

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            // Going into PiP also dismisses the controller; only a real close ends playback.
            if isBeingDismissed, engine?.pictureInPictureActive != true { onClose?() }
        }

        func playerViewControllerWillStartPictureInPicture(_ controller: AVPlayerViewController) {
            engine?.pictureInPictureActive = true
        }

        func playerViewControllerDidStopPictureInPicture(_ controller: AVPlayerViewController) {
            engine?.pictureInPictureActive = false
        }

        #if os(iOS)
        /// Stay on screen behind the PiP window, so returning from it needs no re-presentation.
        func playerViewControllerShouldAutomaticallyDismissAtPictureInPictureStart(_ controller: AVPlayerViewController) -> Bool {
            false
        }
        #endif

        func playerViewController(_ controller: AVPlayerViewController, failedToStartPictureInPictureWithError error: any Error) {
            engine?.pictureInPictureActive = false
        }
    }
}
