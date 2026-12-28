#if os(iOS)
import AVKit
import AetherEngine
import Combine
import SwiftUI

/// Picture in Picture around whichever layer the engine draws into: its AVPlayerLayer, or the software route's display layer.
@MainActor
@Observable
final class PictureInPicture: NSObject, @preconcurrency AVPictureInPictureControllerDelegate {
    /// There is a layer to lift into a window. Steadier than AVKit's `isPictureInPicturePossible`, which flickers across transitions.
    private(set) var isAvailable = false
    private(set) var isActive = false
    /// The player screen is put away while the window plays on.
    var hidesPlayer = false

    @ObservationIgnored private weak var engine: AetherEngine?
    @ObservationIgnored private var controller: AVPictureInPictureController?
    /// The layer or software source the controller was built around, so a reload on the same layer keeps it.
    @ObservationIgnored private var source: AnyObject?
    /// AVKit's go-ahead for the window to fly back, held until the player screen is up again.
    @ObservationIgnored private var restore: ((Bool) -> Void)?
    @ObservationIgnored private var subscriptions: Set<AnyCancellable> = []

    func attach(to engine: AetherEngine) {
        guard self.engine == nil else { return }
        self.engine = engine
        // Both publish in willSet, so the layer is read once the engine has finished the change.
        engine.$currentAVPlayer.combineLatest(engine.$softwarePiPSource)
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak engine] player, software in
                self?.adopt(native: player == nil ? nil : engine?.nativePlayerLayer, software: software)
            }
            .store(in: &subscriptions)
    }

    func toggle() {
        guard let controller else { return }
        controller.isPictureInPictureActive ? controller.stopPictureInPicture() : controller.startPictureInPicture()
    }

    /// Ends the window without ending playback, for a new item or a stop.
    func stop() {
        hidesPlayer = false
        controller?.stopPictureInPicture()
    }

    /// The player screen is back, with a surface for the window to return into.
    func playerShown() {
        guard let restore else { return }
        self.restore = nil
        log("player screen back")
        restore(true)
    }

    private func log(_ event: String) { EngineLog.emit("[imbue] pip: \(event)", category: .engine) }

    /// Each software load builds a new display layer; the native route keeps one layer across its reloads.
    private func adopt(native layer: AVPlayerLayer?, software: SoftwarePiPSource?) {
        let next: AnyObject? = software ?? layer
        guard next !== source else { return }
        source = next
        if controller != nil {
            // The viewer didn't close this window, so what plays now needs its screen back. Before `ended`, which reads as a close while it is away.
            hidesPlayer = false
            ended()
        }
        controller = software?.makePictureInPictureController() ?? layer.flatMap(AVPictureInPictureController.init(playerLayer:))
        controller?.delegate = self
        controller?.canStartPictureInPictureAutomaticallyFromInline = true
        isAvailable = controller != nil
    }

    private func ended() {
        guard isActive else { return }
        isActive = false
        engine?.pictureInPictureActive = false
        if engine?.videoRoute == .loopback { engine?.setNativeSubtitleRendering(false) }
    }

    func pictureInPictureControllerWillStartPictureInPicture(_ controller: AVPictureInPictureController) {
        isActive = true
        engine?.pictureInPictureActive = true
        // Our overlay can't reach the window: the loopback's own renditions carry the subtitle there, the software compositor does on its route.
        if engine?.videoRoute == .loopback { engine?.setNativeSubtitleRendering(true) }
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        log("stopped")
        ended()
    }

    func pictureInPictureController(_ controller: AVPictureInPictureController, failedToStartPictureInPictureWithError error: any Error) {
        ended()
    }

    func pictureInPictureController(_ controller: AVPictureInPictureController,
                                    restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completion: @escaping (Bool) -> Void) {
        log("returning, player screen \(hidesPlayer ? "away" : "up")")
        guard hidesPlayer else { return completion(true) }
        restore = completion
        // The window's own flight is the animation; the screen zooming in first would hold it up.
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { hidesPlayer = false }
    }
}
#endif
