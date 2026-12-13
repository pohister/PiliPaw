import AVKit
import SwiftUI

@MainActor
final class PictureInPicture: NSObject, @MainActor AVPictureInPictureSampleBufferPlaybackDelegate,
    @MainActor AVPictureInPictureControllerDelegate
{
    private weak var playback: Playback?
    private weak var engine: VideoEngine?
    private weak var sourceWindow: NSWindow?
    private weak var floatingWindow: NSWindow?
    private var pendingRestore: ((Bool) -> Void)?
    private var transitioning = false
    private var controller: AVPictureInPictureController?
    private var layer: AVSampleBufferDisplayLayer?

    init?(playback: Playback, engine: VideoEngine) {
        guard AVPictureInPictureController.isPictureInPictureSupported() else { return nil }
        let surface = engine.videoLayer
        super.init()
        self.playback = playback
        self.engine = engine
        layer = surface
        let source = AVPictureInPictureController.ContentSource(
            sampleBufferDisplayLayer: surface, playbackDelegate: self)
        controller = AVPictureInPictureController(contentSource: source)
        controller?.delegate = self
    }

    var active: Bool { transitioning || controller?.isPictureInPictureActive == true }

    func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        transitioning = false
        guard let window = sourceWindow, let view = engine?.view else { return }
        // On macOS AVKit initially reports the inline size even after the
        // panel shrinks. At hand-off its panel covers the original video.
        // Observe only that panel; the user can freely resize either window.
        let origin = window.convertToScreen(view.convert(view.bounds, to: nil))
        floatingWindow = NSApp.windows.first {
            $0 !== window && $0 is NSPanel && !$0.canBecomeKey &&
                abs($0.frame.midX - origin.midX) <= 1 && abs($0.frame.midY - origin.midY) <= 1 &&
                (abs($0.frame.width - origin.width) <= 1 || abs($0.frame.height - origin.height) <= 1)
        }
        if let floatingWindow {
            NotificationCenter.default.addObserver(self, selector: #selector(resizeVideo),
                name: NSWindow.didResizeNotification, object: floatingWindow)
            resizeVideo()
        }
        playback?.showingPiP = true
    }

    @objc private func resizeVideo() {
        if let size = floatingWindow?.contentView?.bounds.size, size.width > 0, size.height > 0 {
            engine?.pictureInPictureSize = size
        }
    }

    func pictureInPictureControllerWillStopPictureInPicture(_ controller: AVPictureInPictureController) {
        // The panel's next resize is AVKit's return animation. Feeding that
        // size back into the renderer would reopen the panel mid-flight.
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResizeNotification, object: floatingWindow)
        transitioning = true
    }

    private func reset() {
        NotificationCenter.default.removeObserver(self)
        pendingRestore?(false)
        pendingRestore = nil
        transitioning = false
        floatingWindow = nil
        sourceWindow = nil
        engine?.pictureInPictureSize = .zero
        if playback?.showingPiP == true { playback?.showingPiP = false }
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        reset()
        playback?.controlsLocked = false
        playback?.reveal()
    }

    func toggle() {
        guard let controller, !transitioning else { return }
        if controller.isPictureInPictureActive {
            transitioning = true
            restore { [weak controller] _ in controller?.stopPictureInPicture() }
        } else if controller.isPictureInPicturePossible, let window = engine?.view.window {
            sourceWindow = window
            transitioning = true
            controller.startPictureInPicture()
        } else {
            playback?.pipError = "当前画面暂不支持画中画"
        }
    }

    func invalidate() { controller?.invalidatePlaybackState() }

    func close() {
        controller?.delegate = nil
        if controller?.isPictureInPictureActive == true { controller?.stopPictureInPicture() }
        reset()
        controller?.contentSource = nil
        controller = nil
        layer = nil
    }

    func pictureInPictureController(_ controller: AVPictureInPictureController, setPlaying playing: Bool) {
        playback?.engine?.setPaused(!playing)
    }
    func pictureInPictureControllerIsPlaybackPaused(_ controller: AVPictureInPictureController) -> Bool {
        playback?.clock.paused ?? true
    }
    func pictureInPictureControllerTimeRangeForPlayback(_ controller: AVPictureInPictureController) -> CMTimeRange {
        guard let playback, let layer else { return .invalid }
        if playback.video.live { return CMTimeRange(start: .zero, duration: .positiveInfinity) }
        let now = layer.controlTimebase?.time ?? CMClockGetTime(CMClockGetHostTimeClock())
        let offset = CMTime(seconds: playback.clock.time, preferredTimescale: 600)
        return CMTimeRange(
            start: now - offset, duration: CMTime(seconds: playback.clock.duration, preferredTimescale: 600))
    }
    func pictureInPictureController(
        _ controller: AVPictureInPictureController, didTransitionToRenderSize newRenderSize: CMVideoDimensions
    ) {}
    func pictureInPictureController(
        _ controller: AVPictureInPictureController, skipByInterval interval: CMTime,
        completion completionHandler: @escaping () -> Void
    ) {
        if let playback, !playback.video.live { playback.seek(playback.clock.time + interval.seconds) }
        completionHandler()
    }
    func pictureInPictureController(
        _ controller: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error
    ) {
        reset()
        playback?.pipError = error.localizedDescription
    }
    func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        restore(completionHandler)
    }

    private func restore(_ completion: @escaping (Bool) -> Void) {
        guard let window = sourceWindow, engine?.view.window === window else { completion(false); return }
        if NSApp.isHidden { NSApp.unhide(nil) }
        NSApp.activate()
        if window.isMiniaturized {
            pendingRestore = completion
            NotificationCenter.default.addObserver(self, selector: #selector(restored),
                name: NSWindow.didDeminiaturizeNotification, object: window)
            window.deminiaturize(nil)
            return
        }
        window.makeKeyAndOrderFront(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        completion(true)
    }
    @objc private func restored() {
        NotificationCenter.default.removeObserver(self, name: NSWindow.didDeminiaturizeNotification, object: sourceWindow)
        guard let completion = pendingRestore else { return }
        pendingRestore = nil
        restore(completion)
    }
}
