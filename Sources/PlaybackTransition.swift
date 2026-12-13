import AVFoundation
import AppKit

// Keep the live sample buffer layer on the compositor and lay out the
// returning SwiftUI page only once, behind the moving video.
@MainActor
final class PlaybackTransition {
    private let source: NSWindow
    private let container: NSView
    private let page: NSView
    private let engine: VideoEngine
    private let background = CALayer()
    private let picture = CALayer()
    private let aspect: CGSize
    private var fromFrame = CGRect.zero
    private let target: CGRect
    private var link: CADisplayLink?
    private var initialStage = CGRect.zero, initialVideo = CGRect.zero, stage = CGRect.zero, video = CGRect.zero
    private var start: CFTimeInterval = 0
    private var duration: CFTimeInterval = 0
    private var completion: (() -> Void)?

    init?(source: NSWindow, player: Playback, target: CGRect) {
        guard player.ready, !player.audioOnly, player.pip?.active != true,
              let engine = player.engine, engine.view.window === source,
              let container = source.contentView, let page = container.subviews.first,
              player.clock.videoSize.width > 0, player.clock.videoSize.height > 0,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return nil }
        self.engine = engine
        aspect = player.clock.videoSize
        self.source = source
        self.container = container
        self.page = page
        self.target = target
    }

    func prepare(player: Playback) {
        initialStage = engine.view.convert(engine.view.bounds, to: container)
        fromFrame = source.frame
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        background.backgroundColor = NSColor.black.cgColor
        background.zPosition = 100
        picture.zPosition = 101
        container.layer?.addSublayer(background)
        container.layer?.addSublayer(picture)
        picture.addSublayer(engine.videoLayer)
        page.autoresizingMask = []
        let content = NSWindow.contentRect(forFrameRect: target, styleMask: source.styleMask.subtracting(.fullScreen))
        page.frame = CGRect(origin: .zero, size: content.size)
        player.fullScreen = false
        container.layoutSubtreeIfNeeded()
        stage = engine.view.convert(engine.view.bounds, to: container)
        initialVideo = AVMakeRect(aspectRatio: aspect, insideRect: initialStage)
        video = AVMakeRect(aspectRatio: aspect, insideRect: stage)
        page.layer?.opacity = 0
        background.frame = initialStage
        picture.frame = initialVideo
        engine.videoLayer.frame = picture.bounds
        CATransaction.commit()
        CATransaction.flush()
    }

    func animate(duration: TimeInterval, completion: @escaping @MainActor () -> Void) {
        self.duration = duration
        self.completion = completion
        self.start = CACurrentMediaTime()
        let display = container.displayLink(target: self, selector: #selector(advance(_:)))
        link = display
        let fps = Float(source.screen?.maximumFramesPerSecond ?? 60)
        display.preferredFrameRateRange = CAFrameRateRange(minimum: min(60, fps), maximum: fps, preferred: fps)
        display.add(to: .main, forMode: .common)
    }

    @objc private func advance(_ link: CADisplayLink) {
        let p = max(0, min(1, (link.targetTimestamp - start) / duration))
        let t = p * p * (3 - 2 * p)
        func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * t }
        func center(_ from: CGRect, _ to: CGRect) -> CGPoint {
            CGPoint(x: mix(from.midX, to.midX), y: mix(from.midY, to.midY))
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let windowFrame = CGRect(x: mix(fromFrame.minX, target.minX), y: mix(fromFrame.minY, target.minY),
                                 width: mix(fromFrame.width, target.width), height: mix(fromFrame.height, target.height))
        source.setFrame(windowFrame.integral, display: false)
        page.layer?.opacity = Float(t)
        background.bounds.size = CGSize(width: mix(initialStage.width, stage.width), height: mix(initialStage.height, stage.height))
        background.position = center(initialStage, stage)
        picture.position = center(initialVideo, video)
        let scale = mix(1, video.width / initialVideo.width)
        picture.transform = CATransform3DMakeScale(scale, scale, 1)
        CATransaction.commit()
        source.displayIfNeeded()
        if p == 1 { completion?() }
    }

    func finish(restore: Bool) {
        link?.invalidate()
        link = nil
        completion = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if restore && source.frame != target { source.setFrame(target, display: false) }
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
