import AVKit
import Combine
import SwiftUI

struct SecureVideoPlayer: UIViewControllerRepresentable {
    let reader: VaultMediaReader
    let onFailure: @MainActor () -> Void
    @Environment(\.isSceneCaptured) private var captured
    @Environment(\.scenePhase) private var scenePhase

    func makeCoordinator() -> Coordinator {
        Coordinator(reader: reader, onFailure: onFailure)
    }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.delegate = context.coordinator
        controller.allowsPictureInPicturePlayback = false
        controller.allowsVideoFrameAnalysis = false
        controller.updatesNowPlayingInfoCenter = false
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        if captured || scenePhase == .background || AppSecurityManager.shared.isLocked {
            context.coordinator.close()
        } else if scenePhase == .active {
            context.coordinator.startIfNeeded(in: controller)
        }
    }

    static func dismantleUIViewController(_ controller: AVPlayerViewController, coordinator: Coordinator) {
        coordinator.close()
    }

    /// The delegate is weak on AVURLAsset. Keep it alive until the item is detached.
    @MainActor
    final class Coordinator: NSObject, @MainActor AVPlayerViewControllerDelegate {
        private let loader: EncryptedAssetResourceLoader
        private weak var controller: AVPlayerViewController?
        private weak var fullscreen: UIViewController?
        private var playbackObservation: (player: AVPlayer, token: Any)?
        private var lockObservation: AnyCancellable?
        private var failureObservation: AnyCancellable?
        private let onFailure: @MainActor () -> Void
        private var closed = false

        init(reader: VaultMediaReader, onFailure: @escaping @MainActor () -> Void = {}) {
            loader = EncryptedAssetResourceLoader(reader: reader)
            self.onFailure = onFailure
        }

        func startIfNeeded(in controller: AVPlayerViewController) {
            guard !closed, self.controller == nil else { return }
            guard !AppSecurityManager.shared.isLocked else { close(); return }
            self.controller = controller
            let item = AVPlayerItem(asset: loader.makeAsset())
            item.preferredForwardBufferDuration = 3
            let player = AVPlayer(playerItem: item)
            player.allowsExternalPlayback = false
            player.audiovisualBackgroundPlaybackPolicy = .pauses
            controller.player = player
            // Stop audio synchronously, even while SwiftUI is dismissing the viewer.
            NotificationCenter.default.addObserver(self, selector: #selector(close),
                                                   name: UIScene.willDeactivateNotification, object: nil)
            lockObservation = AppSecurityManager.shared.$isLocked.sink { [weak self] locked in
                if locked { self?.close() }
            }
            // Loading can fail before playback starts, or a later encrypted
            // range can fail while playing. Both paths revoke the reader.
            let interrupted = NotificationCenter.default.publisher(
                for: AVPlayerItem.failedToPlayToEndTimeNotification, object: item
            ).receive(on: DispatchQueue.main).map { _ in () }
            failureObservation = item.publisher(for: \.status, options: [.initial, .new])
                .receive(on: DispatchQueue.main)
                .filter { $0 == .failed }
                .map { _ in () }
                .merge(with: interrupted)
                .sink { [weak self] in
                    guard let self, !closed else { return }
                    close()
                    onFailure()
                }
            // Observe the actual player so fullscreen and inline playback
            // share the same lifetime. A pause or stall can't keep renewing.
            if AppSecurityManager.shared.autoLock.keepPlaying {
                let session = SecurityManager.shared.generation
                let token = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 2, preferredTimescale: 600),
                                                           queue: .main) { [weak self, weak player] _ in
                    MainActor.assumeIsolated {
                        guard let self, !self.closed, let player else { return }
                        AppSecurityManager.shared.playbackAdvanced(playing: player.timeControlStatus == .playing,
                                                                  session: session)
                    }
                }
                playbackObservation = (player, token)
            }
            player.play()
        }

        func playerViewController(_ playerViewController: AVPlayerViewController,
                                  willBeginFullScreenPresentationWithAnimationCoordinator transition: UIViewControllerTransitionCoordinator) {
            // AVKit presents a separate controller above the SwiftUI host. Keep
            // this coordinator through the transition even if the vault locks.
            guard let destination = transition.viewController(forKey: .to) else { return }
            transition.animate(alongsideTransition: nil) { [self] context in
                if !context.isCancelled { fullScreenDidEnter(destination) }
            }
        }

        func playerViewController(_ playerViewController: AVPlayerViewController,
                                  willEndFullScreenPresentationWithAnimationCoordinator transition: UIViewControllerTransitionCoordinator) {
            guard let destination = fullscreen else { return }
            fullscreen = nil
            transition.animate(alongsideTransition: nil) { [self] context in
                // A cancelled interactive exit leaves the fullscreen controller onscreen.
                if context.isCancelled { fullScreenDidEnter(destination) }
            }
        }

        func fullScreenDidEnter(_ destination: UIViewController) {
            fullscreen = destination
            if closed { dismissFullscreen() }
        }

        private func dismissFullscreen() {
            guard let destination = fullscreen else { return }
            fullscreen = nil
            guard destination.presentingViewController != nil, !destination.isBeingDismissed else { return }
            destination.dismiss(animated: false)
        }

        @objc func close() {
            guard !closed else { return }
            closed = true
            if let playbackObservation {
                playbackObservation.player.removeTimeObserver(playbackObservation.token)
                self.playbackObservation = nil
            }
            lockObservation = nil
            failureObservation = nil
            NotificationCenter.default.removeObserver(self)
            controller?.player?.pause()
            controller?.player?.replaceCurrentItem(with: nil)
            controller?.player = nil
            controller = nil
            loader.close()
            dismissFullscreen()
        }
    }
}
