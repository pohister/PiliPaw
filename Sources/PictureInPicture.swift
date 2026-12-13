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
    private var returnPanel: NSPanel?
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
            NotificationCenter.default.addObserver(self, selector: #selector(resizeVideo(_:)),
                name: NSView.frameDidChangeNotification, object: root)
            resizeVideo()
        } else {
            revealHandoff()
            endPreview()
        }
        playback?.showingPiP = true
    }

    @objc private func resizeVideo(_ notification: Notification? = nil) {
        guard let root = floatingWindow?.contentView, let engine else { return }
        let size = root.bounds.size
        guard size.width > 0 && size.height > 0 else { return }
        if transitioning {
            // The system animates its panel to the inline video rect. Keep
            // the decoder's render size stable and scale the hosted picture
            // with that panel, including the very first enlarged frame.
            let render = engine.pictureInPictureSize
            guard render.width > 0 && render.height > 0 else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            root.layer?.sublayerTransform = CATransform3DMakeScale(size.width / render.width, size.height / render.height, 1)
            CATransaction.commit()
            return
        }
        engine.pictureInPictureSize = size
        if handoffView?.window === root.window { revealHandoff() }
        // didResize may arrive only after a live resize ends. Start the
        // handoff as soon as the panel has its actual floating bounds.
        if notification != nil && preview?.opacity == 1 { finishEntry() }
    }

    private func revealHandoff() {
        guard let handoffView else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        handoffView.alphaValue = 1
        CATransaction.commit()
        self.handoffView = nil
    }

    func pictureInPictureControllerWillStopPictureInPicture(_ controller: AVPictureInPictureController) {
        transitioning = true
    }

    @objc private func finishEntry() {
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResizeNotification, object: floatingWindow)
        fadePreview()
    }

    private func fadePreview() {
        guard let preview, let screen = returnPanel?.screen ?? sourceWindow?.screen else { endPreview(); return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        fade.duration = 3.0 / Double(max(60, screen.maximumFramesPerSecond))
        fade.timingFunction = returnPanel == nil
            ? CAMediaTimingFunction(name: .easeIn)
            : CAMediaTimingFunction(controlPoints: 0.95, 0, 1, 0)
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
        returnPanel?.close()
        returnPanel = nil
    }

    private func reset() {
        revealHandoff()
        endPreview()
        NotificationCenter.default.removeObserver(self)
        pendingRestore?(false)
        pendingRestore = nil
        transitioning = false
        floatingWindow?.contentView?.layer?.sublayerTransform = CATransform3DIdentity
        floatingWindow = nil
        sourceWindow = nil
        layer?.videoGravity = .resizeAspect
        engine?.pictureInPictureSize = .zero
        if playback?.showingPiP == true { playback?.showingPiP = false }
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        reset()
        CATransaction.commit()
        playback?.controlsLocked = false
        playback?.reveal()
    }

    func toggle() {
        guard let controller, !transitioning, playback?.changingFullScreen != true else { return }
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
            mirror(engine, in: host, frame: engine.view.convert(engine.view.bounds, to: host))
        } else {
            playback?.pipError = "当前画面暂不支持画中画"
        }
    }

    private func mirror(_ engine: VideoEngine, in host: NSView, frame: CGRect) {
        let copy = AVSampleBufferDisplayLayer()
        copy.frame = frame
        copy.zPosition = 100
        if returnPanel != nil {
            copy.cornerCurve = .continuous
            copy.cornerRadius = 24
            copy.masksToBounds = true
        }
        host.layer?.addSublayer(copy)
        preview = copy
        NotificationCenter.default.addObserver(self, selector: #selector(previewReady),
            name: .AVSampleBufferDisplayLayerReadyForDisplayDidChange, object: copy)
        engine.mirrorVideo(to: copy)
    }

    @objc nonisolated private func previewReady() {
        DispatchQueue.main.async { [weak self] in self?.previewAvailable() }
    }

    private func previewAvailable() {
        guard let preview, preview.isReadyForDisplay, let host = sourceWindow?.contentView else { return }
        NotificationCenter.default.removeObserver(self, name: .AVSampleBufferDisplayLayerReadyForDisplayDidChange, object: preview)
        if let returnPanel {
            returnPanel.orderFrontRegardless()
            returnPanel.display()
            CATransaction.flush()
            // Allow the window server to present this frame before either
            // process starts resizing its half of the system panel.
            let rate = max(60, returnPanel.screen?.maximumFramesPerSecond ?? 60)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2 / Double(rate)) { [weak self, weak returnPanel] in
                guard let self, let returnPanel, self.returnPanel === returnPanel else { return }
                self.finishRestore()
            }
            return
        }
        // Present the mirrored frame before AVKit hides the original.
        CATransaction.flush()
        let existing = host.subviews
        controller?.startPictureInPicture()
        // AVKit inserts a temporary view here and moves it to its own panel.
        // Its backing layer may not exist yet on a first launch.
        handoffView = host.subviews.first { !existing.contains($0) && $0.frame.intersects(preview.frame) }
        handoffView?.alphaValue = 0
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
        guard let window = sourceWindow, let engine, engine.view.window === window else { completion(false); return }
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
        // AVKit and the system panel commit the first enlarged frame in
        // separate processes. Keep the current picture at the floating
        // position across this handoff, without intercepting focus or clicks.
        guard let floatingWindow, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            completion(true)
            return
        }
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResizeNotification, object: floatingWindow)
        endPreview()
        let panel = NSPanel(contentRect: floatingWindow.frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        guard let view = panel.contentView else { completion(true); return }
        view.wantsLayer = true
        returnPanel = panel
        pendingRestore = completion
        mirror(engine, in: view, frame: view.bounds)
    }

    private func finishRestore() {
        guard let completion = pendingRestore else { return }
        pendingRestore = nil
        guard let window = sourceWindow, let engine, engine.view.window === window else {
            endPreview()
            completion(false)
            return
        }
        // Use the current video rect even if the source was moved or resized.
        // Commit it with the restoration so AVKit moves and scales in one pass.
        let rect = window.convertToScreen(engine.view.convert(engine.videoLayer.frame, to: nil))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        completion(true)
        floatingWindow?.setFrame(rect, display: false)
        fadePreview()
        CATransaction.commit()
        CATransaction.flush()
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
