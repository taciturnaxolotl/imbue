#if os(iOS)
import AVKit
import AetherEngine
import Combine
import SwiftUI

/// Picture in Picture around whichever layer the engine draws into: its AVPlayerLayer, or the software route's display layer.
@MainActor
@Observable
final class PictureInPicture: NSObject, @preconcurrency AVPictureInPictureControllerDelegate {
    private(set) var isPossible = false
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
    @ObservationIgnored private var possible: AnyCancellable?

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
        restore?(true)
        restore = nil
    }

    /// Each software load builds a new display layer; the native route keeps one layer across its reloads.
    private func adopt(native layer: AVPlayerLayer?, software: SoftwarePiPSource?) {
        let next: AnyObject? = software ?? layer
        guard next !== source else { return }
        source = next
        if controller != nil { ended() }
        controller = software?.makePictureInPictureController() ?? layer.flatMap(AVPictureInPictureController.init(playerLayer:))
        controller?.delegate = self
        controller?.canStartPictureInPictureAutomaticallyFromInline = true
        isPossible = false
        possible = controller?.publisher(for: \.isPictureInPicturePossible)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.isPossible = $0 }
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
        ended()
    }

    func pictureInPictureController(_ controller: AVPictureInPictureController, failedToStartPictureInPictureWithError error: any Error) {
        ended()
    }

    func pictureInPictureController(_ controller: AVPictureInPictureController,
                                    restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completion: @escaping (Bool) -> Void) {
        guard hidesPlayer else { return completion(true) }
        restore = completion
        hidesPlayer = false
    }
}

struct PictureInPictureButton: View {
    @Environment(PictureInPicture.self) private var pip

    var body: some View {
        Button(action: pip.toggle) {
            Image(systemName: pip.isActive ? "pip.exit" : "pip.enter").font(.title2)
        }
        .disabled(!pip.isPossible && !pip.isActive)
    }
}
#endif
