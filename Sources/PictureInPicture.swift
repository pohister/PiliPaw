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
    private var landing: PiPLanding?
    private var preview: AVSampleBufferDisplayLayer?
    private var handoffPanel: NSPanel?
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
            $0 !== window && $0 !== handoffPanel && $0 is NSPanel && !$0.canBecomeKey &&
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
        guard !root.bounds.isEmpty, let aspect = playback?.clock.videoSize, aspect.width > 0, aspect.height > 0 else { return }
        let fit = AVMakeRect(aspectRatio: aspect, insideRect: root.bounds)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if !transitioning {
            // Keep the decoded aspect ratio independent of AVKit's integral
            // window bounds. Rounding those back into the source is visible
            // as a vertical step when the inline layer takes over.
            engine.pictureInPictureSize = fit.size
        }
        let render = engine.pictureInPictureSize
        let scale = fit.width / render.width
        var transform = CATransform3DMakeScale(scale, scale, 1)
        transform.m41 = fit.minX
        transform.m42 = fit.minY
        root.layer?.sublayerTransform = transform
        CATransaction.commit()
        if transitioning { return }
        if handoffView?.window === root.window { revealHandoff() }
        // didResize may arrive only after a live resize ends. Start the
        // handoff as soon as the panel has its actual floating bounds.
        if notification != nil {
            if landing != nil { endPreview() }
            else if preview?.opacity == 1 { finishEntry() }
        }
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
        guard let window = sourceWindow, let engine, let floatingWindow else { endPreview(); return }
        let source = window.convertToScreen(engine.view.convert(engine.videoLayer.frame, to: nil))
        let destination = AVMakeRect(aspectRatio: source.size, insideRect: floatingWindow.frame)
        fadePreview(from: source, to: destination, canvas: destination.size)
    }

    private func fadePreview(from: CGRect, to: CGRect, canvas: CGSize) {
        guard let preview, let panel = handoffPanel, let screen = panel.screen else { endPreview(); return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        fade.duration = 3.0 / Double(max(60, screen.maximumFramesPerSecond))
        fade.timingFunction = CAMediaTimingFunction(controlPoints: 0.92, 0, 1, 0)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if !transitioning && to.width < from.width && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            // Start shrinking the live cover as AVKit insets the picture.
            let shrink = CABasicAnimation(keyPath: "transform.scale")
            shrink.fromValue = 1
            shrink.toValue = 1 + (to.width / from.width - 1) * 0.09
            shrink.duration = fade.duration
            shrink.timingFunction = CAMediaTimingFunction(name: .easeIn)
            preview.add(shrink, forKey: "start")
        }
        preview.opacity = 0
        preview.add(fade, forKey: "handoff")
        CATransaction.commit()

        // AVKit's parent transaction can outlive its first frame. Schedule
        // the landing independently, once the system window is in flight.
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(190)) { [weak self, weak preview] in
            guard let self, let preview, self.preview === preview else { return }
            self.landing = PiPLanding(from: from, to: to, canvas: canvas, panel: panel, preview: preview) { [weak self] in
                self?.endPreview()
            }
            if self.landing == nil { self.endPreview() }
        }
    }

    private func endPreview() {
        landing?.hold()
        landing = nil
        guard let preview else { return }
        preview.removeFromSuperlayer()
        engine?.mirrorVideo(to: nil)
        self.preview = nil
        handoffPanel?.close()
        handoffPanel = nil
    }

    private func reset(restored: Bool = false) {
        revealHandoff()
        if restored, let preview, let landing {
            // didStop can arrive a frame before the inline picture is on screen.
            landing.hold()
            let handoff = 2 / Double(max(60, sourceWindow?.screen?.maximumFramesPerSecond ?? 60))
            CATransaction.setCompletionBlock { [weak self, weak preview] in
                DispatchQueue.main.asyncAfter(deadline: .now() + handoff) {
                    if self?.preview === preview { self?.endPreview() }
                }
            }
        } else {
            endPreview()
        }
        NotificationCenter.default.removeObserver(self)
        pendingRestore?(false)
        pendingRestore = nil
        transitioning = false
        floatingWindow?.contentView?.layer?.sublayerTransform = CATransform3DIdentity
        floatingWindow = nil
        sourceWindow = nil
        engine?.pictureInPictureSize = .zero
        if playback?.showingPiP == true { playback?.showingPiP = false }
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        reset(restored: true)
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
                  let aspect = playback?.clock.videoSize, !engine.view.bounds.isEmpty,
                  aspect.width > 0, aspect.height > 0 {
            endPreview()
            sourceWindow = window
            transitioning = true
            engine.pictureInPictureSize = AVMakeRect(aspectRatio: aspect, insideRect: engine.view.bounds).size
            // A live picture above both windows covers the placeholder while
            // the system creates its panel. It uses the same decoded buffers.
            let frame = window.convertToScreen(engine.view.convert(engine.view.bounds, to: nil))
            mirror(engine, at: frame)
        } else {
            playback?.pipError = "当前画面暂不支持画中画"
        }
    }

    private func mirror(_ engine: VideoEngine, at frame: CGRect) {
        let panel = PiPLanding.makePanel(frame.integral)
        guard let host = panel.contentView else {
            panel.close()
            reset()
            playback?.pipError = "无法创建画中画过渡窗口"
            return
        }
        host.wantsLayer = true
        handoffPanel = panel
        let copy = AVSampleBufferDisplayLayer()
        copy.frame = frame.offsetBy(dx: -panel.frame.minX, dy: -panel.frame.minY)
        if pendingRestore != nil {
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
        guard let preview, preview.isReadyForDisplay, let panel = handoffPanel else { return }
        NotificationCenter.default.removeObserver(self, name: .AVSampleBufferDisplayLayerReadyForDisplayDidChange, object: preview)
        panel.orderFrontRegardless()
        panel.display()
        CATransaction.flush()
        if pendingRestore != nil {
            // Let the WindowServer present this frame before either process resizes its panel.
            let rate = max(60, panel.screen?.maximumFramesPerSecond ?? 60)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2 / Double(rate)) { [weak self, weak panel] in
                guard let self, let panel, self.handoffPanel === panel else { return }
                self.finishRestore()
            }
        } else if let host = sourceWindow?.contentView {
            // AVKit's temporary host initially fills the entire page, including
            // the comment column. Reveal it in the floating panel only.
            let existing = host.subviews
            controller?.startPictureInPicture()
            handoffView = host.subviews.first { !existing.contains($0) && $0.frame.intersects(host.bounds) }
            handoffView?.alphaValue = 0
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
        pendingRestore = completion
        mirror(engine, at: floatingWindow.frame)
    }

    private func finishRestore() {
        guard let completion = pendingRestore else { return }
        pendingRestore = nil
        guard let window = sourceWindow, let engine, let handoffPanel, engine.view.window === window else {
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
        fadePreview(from: handoffPanel.frame, to: rect, canvas: engine.view.bounds.size)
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

// AVKit's on-screen window snaps each edge to whole points independently.
// Follow its center along the original path, keeping the mirrored video at
// the source aspect ratio through the last few points of travel.
@MainActor
private final class PiPLanding {
    private let start: CGRect
    private let end: CGRect
    private let preview: AVSampleBufferDisplayLayer
    private let panel: NSPanel
    private let number: CGWindowID
    private let screenTop: CGFloat
    private let finish: () -> Void
    private var display: CADisplayLink?
    private var remaining: CGFloat = 1

    static func makePanel(_ frame: CGRect) -> NSPanel {
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        return panel
    }

    init?(from: CGRect, to: CGRect, canvas: CGSize, panel: NSPanel, preview: AVSampleBufferDisplayLayer, finish: @escaping () -> Void) {
        // The app's AVKit proxy has already jumped to the destination. Only
        // the system panel has the in-flight position. Read geometry only.
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              hypot(from.midX - to.midX, from.midY - to.midY) > 1,
              let screenTop = NSScreen.screens.first?.frame.maxY,
              let agent = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.PIPAgent").first,
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]],
              let row = windows.first(where: { ($0[kCGWindowOwnerPID as String] as? pid_t) == agent.processIdentifier }),
              let number = row[kCGWindowNumber as String] as? CGWindowID else { return nil }
        self.number = number
        self.screenTop = screenTop
        start = from
        end = to
        self.preview = preview
        self.finish = finish
        self.panel = panel
        guard let host = panel.contentView else { return nil }
        panel.setFrame(to.insetBy(dx: -48, dy: -28).integral, display: false)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        preview.cornerCurve = .continuous
        preview.cornerRadius = 24
        preview.masksToBounds = true
        preview.bounds = CGRect(origin: .zero, size: canvas)
        CATransaction.commit()
        let link = host.displayLink(target: self, selector: #selector(advance(_:)))
        display = link
        let fps = Float(panel.screen?.maximumFramesPerSecond ?? 60)
        link.preferredFrameRateRange = CAFrameRateRange(minimum: min(60, fps), maximum: fps, preferred: fps)
        link.add(to: .main, forMode: .common)
        // A hidden panel may stop receiving display callbacks.
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(500)) { [weak self] in
            guard let self, self.display != nil else { return }
            self.finish()
        }
    }

    @objc private func advance(_ link: CADisplayLink) {
        guard let info = CGWindowListCopyWindowInfo(.optionIncludingWindow, number) as? [[String: Any]],
              let box = info.first?[kCGWindowBounds as String] as? [String: Any],
              let frame = CGRect(dictionaryRepresentation: box as CFDictionary) else {
            hold()
            // On return the system window can disappear just before didStop.
            let handoff = 3 * (link.targetTimestamp - link.timestamp)
            DispatchQueue.main.asyncAfter(deadline: .now() + handoff) { [weak self] in self?.finish() }
            return
        }
        let dx = start.midX - end.midX, dy = start.midY - end.midY
        let distance = hypot(dx, dy)
        let x = frame.midX - end.midX
        let y = screenTop - frame.midY - end.midY
        // Project the remote window onto the path, ignoring tiny backward
        // rounding steps. Stop if the user drags it away from that path.
        guard abs(dx * y - dy * x) / distance < 5 else { finish(); return }
        remaining = max(0, min(remaining, (dx * x + dy * y) / (distance * distance)))
        // Limit the overlay to the last 14 pt of vertical travel and 28 pt
        // of translation. Use a single scale for both axes.
        let points = remaining * max(abs(dy) + abs(start.height - end.height) / 2, distance / 2)
        guard points < 14 else { return }
        let t = remaining * min(1, max(0, (points - 0.75) / 2))
        let scale = 1 + (start.width / end.width - 1) * t
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        preview.position = CGPoint(x: end.midX + dx * t - panel.frame.minX, y: end.midY + dy * t - panel.frame.minY)
        preview.setAffineTransform(CGAffineTransform(scaleX: scale, y: scale))
        preview.opacity = 1
        CATransaction.commit()
        CATransaction.flush()
    }

    func hold() {
        display?.invalidate()
        display = nil
    }
}
