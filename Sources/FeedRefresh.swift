import SwiftUI

/// The original indicator travels one padded diameter before its top
/// reaches the selected height. The last half-length is overscroll.
struct RefreshMetrics {
    static let defaultHeight = 20.0
    static let heightRange = 10.0...100.0
    static let size: CGFloat = 49
    let height: Double

    var trigger: CGFloat { Self.size + height }
    var extent: CGFloat { trigger * 1.5 }
}

/// Observe a deliberate downward trackpad pull without taking wheel events
/// away from AppKit's scroll physics or the horizontal creator strip.
struct FeedRefresh: NSViewRepresentable {
    let id: AnyHashable
    let enabled: Bool
    var refreshing = false
    @AppStorage("pullToRefresh") var allowPull = true
    @AppStorage("refreshDisplacement") var height = RefreshMetrics.defaultHeight
    let refresh: @MainActor () -> Void

    final class Indicator: NSView {
        private var page: AnyHashable?
        private var refresh: (@MainActor () -> Void)?
        var monitor: Any?
        private var distance: CGFloat?
        private var direction: CGPoint?
        private var rejected = false
        private var travel: CGFloat = 0
        private weak var scroll: NSScrollView?
        private var metrics = RefreshMetrics(height: RefreshMetrics.defaultHeight)
        private let disc = CALayer()
        private let arrow = CAShapeLayer()
        private let tip = CAShapeLayer()
        private var spinning = false
        private var busy = false
        private var settle: Task<Void, Never>?
        private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
        private static let sweepCurve = UnitCurve.bezier(
            startControlPoint: UnitPoint(x: 0.4, y: 0), endControlPoint: UnitPoint(x: 0.2, y: 1))

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.masksToBounds = true
            let diameter = RefreshMetrics.size - 8
            disc.bounds = CGRect(x: 0, y: 0, width: diameter, height: diameter)
            disc.cornerRadius = diameter / 2
            disc.shadowColor = NSColor.black.cgColor
            disc.shadowOpacity = 0.17
            disc.shadowOffset = CGSize(width: 0, height: -1)
            disc.shadowRadius = 3
            disc.opacity = 0
            layer?.addSublayer(disc)
            arrow.frame = disc.bounds
            arrow.fillColor = nil
            arrow.lineCap = .round
            arrow.lineWidth = 2.5
            arrow.strokeColor = NSColor(Color.bili).cgColor
            let center = CGPoint(x: disc.bounds.midX, y: disc.bounds.midY)
            let radius = diameter / 2 - 12
            let path = CGMutablePath()
            path.addArc(center: center, radius: radius, startAngle: .pi / 2, endAngle: -1.5 * .pi, clockwise: true)
            arrow.path = path
            disc.addSublayer(arrow)
            tip.frame = arrow.bounds
            tip.fillColor = arrow.strokeColor
            arrow.addSublayer(tip)
        }
        required init?(coder: NSCoder) { fatalError() }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func configure(_ input: FeedRefresh) {
            if input.id != page || input.height != metrics.height || !input.allowPull && !input.refreshing {
                if distance != nil || spinning { reset(animated: false) }
            }
            metrics = RefreshMetrics(height: input.height)
            page = input.id
            refresh = input.allowPull && input.enabled ? input.refresh : nil
            busy = input.refreshing || !input.enabled
            if input.refreshing && !spinning { beginRefresh(request: false) }
            else if spinning && !busy && settle == nil { reset(completed: true) }
            else if distance != nil && refresh == nil { reset() }
        }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            position(at: travel)
            CATransaction.commit()
        }

        private func position(at travel: CGFloat) {
            let offset = reduceMotion && travel > 0 ? metrics.trigger : min(travel, metrics.extent)
            disc.position = CGPoint(x: bounds.midX, y: bounds.maxY + RefreshMetrics.size / 2 - offset)
        }

        // The head grows during the first part of the drag. Once the arc
        // is full it keeps rotating with the pull, including the overshoot.
        private func drawPull(_ travel: CGFloat, duration: TimeInterval = 0) {
            self.travel = travel
            if duration == 0 {
                disc.removeAllAnimations()
                arrow.removeAllAnimations()
                tip.removeAllAnimations()
            }
            let value = 0.75 * min(1, travel / metrics.extent)
            let head = max(0, min(1, (value - 0.1) / 0.23))
            let turn = value < 0.33 ? -0.1 - 0.1 * value / 0.33 : -0.2 + 1.55 * (value - 0.33) / 0.67
            let rotation = turn + (0.25 + 1.333 / 2.222) * head
            let sweep = 0.7875 * Self.sweepCurve.value(at: head)
            CATransaction.begin()
            CATransaction.setDisableActions(duration == 0 || reduceMotion)
            CATransaction.setAnimationDuration(duration)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .linear))
            effectiveAppearance.performAsCurrentDrawingAppearance {
                disc.backgroundColor = NSColor.controlBackgroundColor.cgColor
            }
            disc.opacity = 1
            disc.transform = CATransform3DIdentity
            position(at: travel)
            arrow.opacity = Float(min(1, travel / metrics.trigger))
            arrow.strokeEnd = sweep
            arrow.transform = CATransform3DMakeRotation(reduceMotion ? 0 : -rotation * .pi, 0, 0, 1)
            let half = arrow.lineWidth * 2 * head
            let x = arrow.bounds.midX, y = arrow.bounds.maxY - 12
            let triangle = CGMutablePath()
            triangle.move(to: CGPoint(x: x, y: y - half))
            triangle.addLine(to: CGPoint(x: x, y: y + half))
            triangle.addLine(to: CGPoint(x: x + half, y: y))
            triangle.closeSubpath()
            tip.path = triangle
            tip.transform = CATransform3DMakeRotation(-2 * .pi * sweep, 0, 0, 1)
            tip.isHidden = false
            CATransaction.commit()
        }

        private func startSpinner() {
            guard !reduceMotion else { return }
            tip.isHidden = true
            // Continue from the full arc, alternating the trailing and leading
            // ends every half cycle while the ring itself turns once in 2.222s.
            let rotation = CAKeyframeAnimation(keyPath: "transform.rotation.z")
            rotation.values = (0...40).map { index in
                let t = Double(index) / 40
                let tail = Self.sweepCurve.value(at: min(1, 2 * t))
                return -2 * Double.pi * (0.75 * tail + (0.25 + 1.333 / 2.222) * t)
            }
            rotation.isAdditive = true
            rotation.isCumulative = true
            let sweep = CAKeyframeAnimation(keyPath: "strokeEnd")
            sweep.values = [0.7875, 0.0375, 0.7875]
            let timing = CAMediaTimingFunction(controlPoints: 0.4, 0, 0.2, 1)
            sweep.timingFunctions = [timing, timing]
            for animation in [rotation, sweep] {
                animation.duration = 1.333
                animation.repeatCount = .infinity
                arrow.add(animation, forKey: animation.keyPath)
            }
        }

        private func beginRefresh(request: Bool) {
            scroll = nil
            distance = nil
            spinning = true
            drawPull(metrics.trigger, duration: 0.15)
            // The original dispatches the refresh after snapping into place.
            // A page change or disabling the gesture must cancel a pending pull.
            settle = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
                guard let self else { return }
                startSpinner()
                if request && !busy { refresh?() }
                // Let SwiftUI publish the loading state. A local refresh can
                // also finish synchronously, with no busy update at all.
                await Task.yield()
                guard !Task.isCancelled else { return }
                settle = nil
                if !busy { reset(completed: true) }
            }
        }

        func reset(completed: Bool = false, animated: Bool = true) {
            settle?.cancel()
            settle = nil
            scroll = nil
            if distance != nil { rejected = true }
            distance = nil
            spinning = false
            arrow.removeAllAnimations()
            if !animated || reduceMotion || travel == 0 {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                disc.removeAllAnimations()
                disc.opacity = 0
                travel = 0
                position(at: 0)
                CATransaction.commit()
            } else if completed {
                CATransaction.begin()
                CATransaction.setAnimationDuration(0.2)
                CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .linear))
                disc.transform = CATransform3DMakeScale(0, 0, 1)
                CATransaction.commit()
            } else {
                drawPull(0, duration: 0.2)
            }
        }

        // Resolve the document once per gesture. A nested horizontal strip
        // must not take the place of the vertically scrolling list.
        private func target(in root: NSView, at point: NSPoint) -> NSScrollView? {
            let hit = root.hitTest(point)
            var candidate = (hit as? NSScrollView) ?? hit?.enclosingScrollView
            while let sc = candidate {
                if sc.hasVerticalScroller || !sc.hasHorizontalScroller { return sc }
                candidate = sc.superview?.enclosingScrollView
            }
            // A filter bar can be a sibling of the scroll view beneath it.
            func find(_ view: NSView) -> NSScrollView? {
                guard !view.isHidden, view.bounds.contains(view.convert(point, from: nil)) else { return nil }
                if let page = view as? NSScrollView, page.hasVerticalScroller { return page }
                for child in view.subviews.reversed() {
                    if let page = find(child) { return page }
                }
                return nil
            }
            return find(root)
        }

        func observe(_ event: NSEvent) {
            guard let window, event.window === window, event.hasPreciseScrollingDeltas else { return }
            let phase = event.phase
            let handoff = event.momentumPhase.contains(.began)
            guard !phase.isEmpty || handoff else { return }
            let ending = phase.contains(.ended) || handoff
            if phase.contains(.cancelled) {
                if distance != nil { reset() }
                rejected = false
                return
            }
            if phase.contains(.began) || phase.contains(.mayBegin) {
                if distance != nil { reset(animated: false) }
                rejected = false
            }
            defer { if ending { rejected = false } }
            guard !rejected, !spinning, refresh != nil,
                  event.momentumPhase.isEmpty || ending else { return }
            if distance == nil {
                // The window can become active or finish loading mid-gesture.
                // Never restart a rejected horizontal pull on a later change.
                guard phase.contains(.began) || phase.contains(.changed) else { return }
                let point = event.locationInWindow
                guard let root = window.contentView,
                    event.modifierFlags.intersection([.command, .control, .shift]).isEmpty,
                    visibleRect.contains(convert(point, from: nil)) else {
                    rejected = true
                    return
                }
                scroll = target(in: root, at: point)
                direction = .zero
                distance = 0
            }
            guard let previous = distance else { return }
            if window.attachedSheet != nil || isHiddenOrHasHiddenAncestor {
                reset()
                return
            }
            // Include the last finger sample, but none of the momentum.
            let delta = event.momentumPhase.isEmpty ? event.scrollingDeltaY : 0
            if var vector = direction {
                vector.x += event.scrollingDeltaX
                vector.y += delta
                if max(abs(vector.x), abs(vector.y)) < 8 {
                    direction = vector
                } else if vector.y < abs(vector.x) {
                    reset()
                    return
                } else {
                    direction = nil
                }
            }
            // The monitor runs before AppKit scrolls. A single quick sample
            // can both finish the trip to the top and pull past it.
            var pull = previous + delta
            if previous == 0, let scroll {
                let remaining = scroll.contentView.bounds.minY + scroll.contentInsets.top
                if remaining > 1 { pull = delta - remaining }
            }
            pull = max(0, pull)
            distance = pull
            if ending {
                if pull >= metrics.trigger { beginRefresh(request: true) }
                else { reset() }
            } else if direction == nil && pull != previous {
                drawPull(pull)
            }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Indicator, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: .zero)
    }

    func makeNSView(context: Context) -> Indicator {
        let view = Indicator()
        view.configure(self)
        view.monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak view] event in
            view?.observe(event)
            return event
        }
        return view
    }
    func updateNSView(_ view: Indicator, context: Context) { view.configure(self) }
    static func dismantleNSView(_ view: Indicator, coordinator: ()) {
        view.reset(animated: false)
        if let monitor = view.monitor { NSEvent.removeMonitor(monitor) }
    }
}

extension View {
    func pullToRefresh(id: AnyHashable, enabled: Bool = true, refreshing: Bool = false, action: @escaping @MainActor () -> Void) -> some View {
        overlay {
            FeedRefresh(id: id, enabled: enabled, refreshing: refreshing, refresh: action)
                .allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}
