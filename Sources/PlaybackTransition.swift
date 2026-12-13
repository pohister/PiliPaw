import AVFoundation
import AppKit

// Keep the page at its windowed coordinates on a transparent full-screen
// canvas. The black stage and the live picture follow one reversible path.
@MainActor
final class PlaybackTransition {
    private let source: NSWindow
    private let container: NSView
    private let page: NSView
    private let engine: VideoEngine
    private let background = CALayer()
    private let picture = CALayer()
    private let windowed: CGRect
    private let fullscreen: CGRect
    let entering: Bool
    private var stage = CGRect.zero
    private var video = CGRect.zero
    private let fullStage: CGRect
    private let fullVideo: CGRect
    private let aspect: CGSize
    private let backdrop: NSColor
    private let opaque: Bool
    private let pageColor: CGColor?
    private var link: CADisplayLink?
    private var lastFrame: CFTimeInterval = 0
    private var elapsed: Double = 0
    private var deadline: CFTimeInterval = 0
    private var completion: (() -> Void)?

    init?(source: NSWindow, player: Playback, windowed: CGRect, fullscreen: CGRect, entering: Bool) {
        guard player.ready, !player.audioOnly, player.pip?.active != true,
              let engine = player.engine, engine.view.window === source,
              let container = source.contentView, let page = container.subviews.first,
              player.clock.videoSize.width > 0, player.clock.videoSize.height > 0,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return nil }
        self.engine = engine
        backdrop = source.backgroundColor
        opaque = source.isOpaque
        pageColor = page.layer?.backgroundColor
        aspect = player.clock.videoSize
        self.source = source
        self.container = container
        self.page = page
        self.windowed = windowed
        self.fullscreen = fullscreen
        self.entering = entering
        fullStage = CGRect(origin: .zero, size: fullscreen.size)
        fullVideo = AVMakeRect(aspectRatio: aspect, insideRect: fullStage)
    }

    func prepare(player: Playback) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        background.backgroundColor = NSColor.black.cgColor
        background.zPosition = 100
        picture.zPosition = 101
        container.layer?.addSublayer(background)
        container.layer?.addSublayer(picture)
        picture.addSublayer(engine.videoLayer)
        page.autoresizingMask = []
        let content = NSWindow.contentRect(forFrameRect: windowed, styleMask: source.styleMask.subtracting(.fullScreen))
        source.isOpaque = false
        source.backgroundColor = .clear
        page.layer?.backgroundColor = backdrop.cgColor
        page.frame = content.offsetBy(dx: -fullscreen.minX, dy: -fullscreen.minY)
        if !entering { player.fullScreen = false }
        container.layoutSubtreeIfNeeded()
        stage = engine.view.convert(engine.view.bounds, to: container)
        video = AVMakeRect(aspectRatio: aspect, insideRect: stage)
        picture.bounds = CGRect(origin: .zero, size: fullVideo.size)
        engine.videoLayer.frame = picture.bounds
        // Set the page and picture in screen coordinates before expanding
        // the window. Otherwise its old contents can flash at the new origin.
        apply(entering ? 0 : 1)
        if entering { source.setFrame(fullscreen, display: false) }
        source.invalidateShadow()
        CATransaction.commit()
        CATransaction.flush()
    }

    func animate(duration: TimeInterval, completion: @escaping @MainActor () -> Void) {
        self.completion = completion
        deadline = CACurrentMediaTime() + duration
        let display = container.displayLink(target: self, selector: #selector(advance(_:)))
        link = display
        let fps = Float(source.screen?.maximumFramesPerSecond ?? 60)
        display.preferredFrameRateRange = CAFrameRateRange(minimum: min(60, fps), maximum: fps, preferred: fps)
        display.add(to: .main, forMode: .common)
    }

    @objc private func advance(_ link: CADisplayLink) {
        let next = link.targetTimestamp
        let remaining = deadline - next
        // AppKit can hold the first callback while setting up the new Space.
        // Redistribute that time across the remaining frames instead of
        // skipping ahead on the first callback after a stall.
        let interval = next - link.timestamp
        let step = min(lastFrame > 0 ? next - lastFrame : interval, 2 * interval)
        lastFrame = next
        elapsed = remaining <= 0 ? 1 : elapsed + (1 - elapsed) * step / (remaining + step)
        let p = entering ? elapsed : 1 - elapsed
        let eased = p * (2 - p)
        let t = eased * eased
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        apply(t)
        // Only the opaque region moves. Update the window outline without
        // resizing the frame or laying out the entire page on each tick.
        source.invalidateShadow()
        CATransaction.commit()
        CATransaction.flush()
        if elapsed == 1 { completion?() }
    }

    private func apply(_ t: CGFloat) {
        func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * t }
        func center(_ from: CGRect, _ to: CGRect) -> CGPoint {
            CGPoint(x: mix(from.midX, to.midX), y: mix(from.midY, to.midY))
        }
        page.layer?.opacity = Float(1 - t)
        background.bounds.size = CGSize(width: mix(stage.width, fullStage.width), height: mix(stage.height, fullStage.height))
        background.position = center(stage, fullStage)
        picture.position = center(video, fullVideo)
        let scale = mix(video.width / fullVideo.width, 1)
        picture.transform = CATransform3DMakeScale(scale, scale, 1)
    }

    func finish(completed: Bool) {
        link?.invalidate()
        link = nil
        completion = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if !entering && completed { source.styleMask.remove(.fullScreen) }
        source.backgroundColor = backdrop
        source.isOpaque = opaque
        page.layer?.backgroundColor = pageColor
        let target = entering ? fullscreen : windowed
        if completed && source.frame != target { source.setFrame(target, display: false) }
        page.layer?.opacity = 1
        page.frame = container.bounds
        page.autoresizingMask = [.width, .height]
        container.layoutSubtreeIfNeeded()
        if engine.videoLayer.superlayer === picture {
            engine.view.layer?.addSublayer(engine.videoLayer)
            engine.pictureInPictureSize = .zero
        }
        background.removeFromSuperlayer()
        picture.removeFromSuperlayer()
        CATransaction.commit()
        source.displayIfNeeded()
        CATransaction.flush()
    }
}
