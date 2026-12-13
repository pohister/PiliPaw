import SwiftUI

/// Observe a deliberate downward trackpad pull without taking wheel events
/// away from AppKit's scroll physics or the horizontal creator strip.
struct FeedRefresh: NSViewRepresentable {
    let id: AnyHashable
    let enabled: Bool
    var refreshing = false
    @AppStorage("pullToRefresh") var allowPull = true
    let refresh: @MainActor () -> Void

    final class Indicator: NSView {
        private var page: AnyHashable?
        private var refresh: (@MainActor () -> Void)?
        var monitor: Any?
        private var distance: CGFloat?
        private weak var scroll: NSScrollView?
        private let threshold: CGFloat = 112
        private let disc = CALayer()
        private let arrow = CAShapeLayer()
        private var spinning = false
        private var busy = false
        private var settle: Task<Void, Never>?

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            disc.bounds = CGRect(x: 0, y: 0, width: 36, height: 36)
            disc.cornerRadius = 18
            disc.shadowColor = NSColor.black.cgColor
            disc.shadowOpacity = 0.17
            disc.shadowOffset = CGSize(width: 0, height: -1)
            disc.shadowRadius = 3
            disc.opacity = 0
            layer?.addSublayer(disc)
            arrow.frame = disc.bounds
            arrow.fillColor = nil
            arrow.lineCap = .round
            arrow.lineJoin = .round
            arrow.lineWidth = 2.2
            arrow.strokeColor = NSColor(Color.bili).cgColor
            disc.addSublayer(arrow)
        }
        required init?(coder: NSCoder) { fatalError() }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func configure(_ input: FeedRefresh) {
            if input.id != page || !input.allowPull && !input.refreshing {
                if distance != nil || spinning { reset() }
            }
            page = input.id
            refresh = input.allowPull && input.enabled ? input.refresh : nil
            busy = input.refreshing || !input.enabled
            if input.refreshing && !spinning { beginRefresh() }
            else if spinning && !busy && settle == nil { reset(completed: true) }
            else if distance != nil && refresh == nil { reset() }
        }

        // As in the original indicator, allow 1.5x travel and grow the arc
        // to three quarters of a turn. The arrowhead follows the end of the arc.
        private func drawPull(_ fraction: CGFloat, duration: TimeInterval = 0) {
            let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            let path = CGMutablePath()
            let angle = CGFloat.pi * min(1.65, 1.5 * fraction)
            path.addArc(center: CGPoint(x: 18, y: 18), radius: 8.5,
                        startAngle: angle, endAngle: 0, clockwise: true)
            path.move(to: CGPoint(x: 22.5, y: 21))
            path.addLine(to: CGPoint(x: 26.5, y: 16))
            path.addLine(to: CGPoint(x: 30.5, y: 21))
            CATransaction.begin()
            CATransaction.setDisableActions(duration == 0 || reduce)
            CATransaction.setAnimationDuration(duration)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
            effectiveAppearance.performAsCurrentDrawingAppearance {
                disc.backgroundColor = NSColor.controlBackgroundColor.cgColor
            }
            disc.opacity = Float(min(1, fraction * 2))
            disc.transform = CATransform3DIdentity
            disc.position = CGPoint(x: bounds.midX, y: bounds.maxY - (reduce ? 36 : 55 * fraction - 18))
            arrow.path = path
            arrow.opacity = Float(min(1, fraction))
            arrow.transform = CATransform3DMakeRotation(reduce ? 0 : (1.5 - fraction) * .pi, 0, 0, 1)
            CATransaction.commit()
        }

        private func beginRefresh() {
            scroll = nil
            distance = nil
            spinning = true
            drawPull(1, duration: 0.15)
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                let rotation = CABasicAnimation(keyPath: "transform.rotation.z")
                rotation.byValue = -2 * Double.pi
                rotation.duration = 0.82
                rotation.repeatCount = .infinity
                rotation.isAdditive = true
                arrow.add(rotation, forKey: "rotate")
            }
            // A local refresh may finish synchronously without a busy update.
            settle = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
                guard let self else { return }
                settle = nil
                if !busy { reset(completed: true) }
            }
        }

        func reset(completed: Bool = false) {
            settle?.cancel()
            settle = nil
            scroll = nil
            distance = nil
            spinning = false
            arrow.removeAnimation(forKey: "rotate")
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.2)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                if completed { disc.transform = CATransform3DMakeScale(0.01, 0.01, 1) }
                else { disc.position.y = bounds.maxY + 18 }
            }
            disc.opacity = 0
            CATransaction.commit()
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
            guard let window, event.window === window, event.hasPreciseScrollingDeltas,
                event.momentumPhase.isEmpty, !event.phase.isEmpty, let refresh else { return }
            guard !spinning else { return }
            if event.phase.contains(.began) {
                if distance != nil { reset() }
                let point = event.locationInWindow
                guard window.attachedSheet == nil, let root = window.contentView,
                    event.modifierFlags.intersection([.command, .control, .shift]).isEmpty,
                    bounds.contains(convert(point, from: nil)), !isHiddenOrHasHiddenAncestor,
                    !visibleRect.isEmpty else { return }
                scroll = target(in: root, at: point)
                distance = 0
            }
            guard let previous = distance else { return }
            if event.phase.contains(.cancelled) || window.attachedSheet != nil || isHiddenOrHasHiddenAncestor {
                reset()
                return
            }
            if event.phase.contains(.ended) {
                if previous >= threshold {
                    beginRefresh()
                    refresh()
                } else { reset() }
                return
            }
            let delta = event.scrollingDeltaY
            if previous == 0 && (delta < 0 || abs(event.scrollingDeltaX) > abs(delta)) {
                // The first precise sample can be a 1–2 point horizontal wobble.
                if max(abs(delta), abs(event.scrollingDeltaX)) < 4 { return }
                reset()
                return
            }
            // The monitor runs before AppKit scrolls. A single quick sample
            // can both finish the trip to the top and pull past it.
            var pull = previous + delta
            if let scroll {
                let remaining = scroll.contentView.bounds.minY + scroll.contentInsets.top
                if remaining > 1 { pull = delta - remaining }
            }
            pull = max(0, min(threshold * 1.5, pull))
            distance = pull
            drawPull(pull / threshold)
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
        view.reset()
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
