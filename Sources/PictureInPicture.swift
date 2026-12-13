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
    private weak var handoffView: NSView?
    private var preview: AVSampleBufferDisplayLayer?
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
        if let root = floatingWindow?.contentView {
            root.postsFrameChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(finishEntry),
                name: NSWindow.didResizeNotification, object: floatingWindow)
            NotificationCenter.default.addObserver(self, selector: #selector(resizeVideo),
                name: NSView.frameDidChangeNotification, object: root)
            resizeVideo()
        } else {
            revealHandoff()
            endPreview()
        }
        playback?.showingPiP = true
    }

    @objc private func resizeVideo() {
        guard !transitioning, let root = floatingWindow?.contentView, let engine else { return }
        let size = root.bounds.size
        guard size.width > 0 && size.height > 0 else { return }
        engine.pictureInPictureSize = size
        if handoffView?.window === root.window { revealHandoff() }
    }

    private func revealHandoff() {
        guard let handoffView else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        handoffView.layer?.opacity = 1
        CATransaction.commit()
        self.handoffView = nil
    }

    func pictureInPictureControllerWillStopPictureInPicture(_ controller: AVPictureInPictureController) {
        transitioning = true
    }

    @objc private func finishEntry() {
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResizeNotification, object: floatingWindow)
        // The system panel is composited separately. Fade across the first
        // three display intervals instead of removing the inline picture early.
        guard let preview, let screen = sourceWindow?.screen else { endPreview(); return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        fade.duration = 3.0 / Double(max(60, screen.maximumFramesPerSecond))
        fade.timingFunction = CAMediaTimingFunction(name: .easeIn)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak self, weak preview] in
            DispatchQueue.main.async {
                if self?.preview === preview { self?.endPreview() }
            }
        }
        preview.opacity = 0
        preview.add(fade, forKey: "handoff")
        CATransaction.commit()
    }

    private func endPreview() {
        guard let preview else { return }
        preview.removeFromSuperlayer()
        engine?.mirrorVideo(to: nil)
        self.preview = nil
    }

    private func reset() {
        revealHandoff()
        endPreview()
        NotificationCenter.default.removeObserver(self)
        pendingRestore?(false)
        pendingRestore = nil
        transitioning = false
        floatingWindow = nil
        sourceWindow = nil
        layer?.videoGravity = .resizeAspect
        engine?.pictureInPictureSize = .zero
        if playback?.showingPiP == true { playback?.showingPiP = false }
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        // At this point AVKit has handed the live layer back at the same
        // size as the panel. Only the inline compositor handles the zoom.
        let initial = layer?.frame ?? .zero
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        reset()
        if let layer, let aspect = playback?.clock.videoSize, aspect.width > 0, aspect.height > 0,
           !initial.isEmpty, !layer.bounds.isEmpty, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let target = AVMakeRect(aspectRatio: aspect, insideRect: layer.bounds)
            let zoom = CABasicAnimation(keyPath: "transform.scale")
            zoom.fromValue = initial.width / target.width
            zoom.toValue = 1
            zoom.duration = 0.22
            zoom.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            layer.add(zoom, forKey: "returnFromPiP")
        }
        CATransaction.commit()
        playback?.controlsLocked = false
        playback?.reveal()
    }

    func toggle() {
        guard let controller, !transitioning, playback?.returningFromFullScreen != true else { return }
        if controller.isPictureInPictureActive {
            transitioning = true
            // AVKit requests restoration for both the player and the system
            // button. Restore and resize only once, in the delegate callback.
            controller.stopPictureInPicture()
        } else if controller.isPictureInPicturePossible, let engine, let window = engine.view.window,
                  let host = window.contentView, let aspect = playback?.clock.videoSize,
                  aspect.width > 0, aspect.height > 0 {
            sourceWindow = window
            transitioning = true
            engine.pictureInPictureSize = AVMakeRect(aspectRatio: aspect, insideRect: engine.view.bounds).size
            layer?.videoGravity = .resize
            // AVKit covers the inline video with its placeholder before the
            // system panel exists. Keep presenting the same decoded buffers
            // at the inline position until the panel takes its first frame.
            let copy = AVSampleBufferDisplayLayer()
            copy.frame = engine.view.convert(engine.view.bounds, to: host)
            copy.zPosition = 100
            host.layer?.addSublayer(copy)
            preview = copy
            NotificationCenter.default.addObserver(self, selector: #selector(previewReady),
                name: .AVSampleBufferDisplayLayerReadyForDisplayDidChange, object: copy)
            engine.mirrorVideo(to: copy)
        } else {
            playback?.pipError = "当前画面暂不支持画中画"
        }
    }

    @objc nonisolated private func previewReady() {
        DispatchQueue.main.async { [weak self] in self?.beginEntry() }
    }

    private func beginEntry() {
        guard let preview, preview.isReadyForDisplay, let host = sourceWindow?.contentView else { return }
        NotificationCenter.default.removeObserver(self, name: .AVSampleBufferDisplayLayerReadyForDisplayDidChange, object: preview)
        let existing = host.subviews
        controller?.startPictureInPicture()
        // AVKit inserts a temporary view here and moves it to its own panel.
        // Its first layout can extend over the sidebar and title bar.
        handoffView = host.subviews.first { !existing.contains($0) && $0.frame.intersects(preview.frame) }
        handoffView?.layer?.opacity = 0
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
        transitioning = true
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
        // Keep the current render size for AVKit's flight to the inline
        // center. Resizing both processes during the flight can crop or
        // shrink a frame when their Core Animation transactions differ.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.setAffineTransform(.identity)
        CATransaction.commit()
        CATransaction.flush()
        completion(true)
    }

    @objc private func restored() {
        NotificationCenter.default.removeObserver(self, name: NSWindow.didDeminiaturizeNotification, object: sourceWindow)
        // didDeminiaturize arrives slightly before the Dock finishes presenting
        // the restored window. Let it settle before starting a second animation.
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(80)) { [weak self] in
            guard let self, let completion = self.pendingRestore else { return }
            self.pendingRestore = nil
            self.restore(completion)
        }
    }
}
