import SwiftUI

/// Observe a deliberate downward trackpad pull without taking wheel events
/// away from AppKit's scroll physics or the horizontal creator strip.
struct FeedRefresh: NSViewRepresentable {
    let id: AnyHashable
    let enabled: Bool
    let refresh: @MainActor () -> Void

    final class Indicator: NSView {
        private var page: AnyHashable?
        private var refresh: (@MainActor () -> Void)?
        var monitor: Any?
        private var distance: CGFloat?
        private weak var scroll: NSScrollView?
        private let threshold: CGFloat = 96
        private let label = NSTextField(labelWithString: "")

        override init(frame: NSRect) {
            super.init(frame: frame)
            label.font = .systemFont(ofSize: 12, weight: .medium)
            label.alignment = .center
            label.wantsLayer = true
            label.layer?.cornerRadius = 14
            label.layer?.masksToBounds = true
            label.isHidden = true
            addSubview(label)
        }
        required init?(coder: NSCoder) { fatalError() }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        func configure(_ input: FeedRefresh) {
            if input.id != page || !input.enabled { reset() }
            page = input.id
            refresh = input.enabled ? input.refresh : nil
        }
        func reset() {
            scroll = nil
            distance = nil
            label.isHidden = true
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
            if event.phase.contains(.began) {
                reset()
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
                reset()
                if previous >= threshold { refresh() }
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
            label.isHidden = pull < 12
            if label.isHidden { return }
            label.stringValue = pull >= threshold ? "↑  松开刷新" : "↓  下拉刷新"
            effectiveAppearance.performAsCurrentDrawingAppearance {
                label.layer?.backgroundColor = NSColor.controlBackgroundColor.withAlphaComponent(0.95).cgColor
            }
            label.frame = NSRect(x: bounds.midX - 55, y: bounds.maxY - 42 - min(20, pull / 5), width: 110, height: 28)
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
        if let monitor = view.monitor { NSEvent.removeMonitor(monitor) }
    }
}

extension View {
    func pullToRefresh(id: AnyHashable, enabled: Bool = true, action: @escaping @MainActor () -> Void) -> some View {
        overlay {
            FeedRefresh(id: id, enabled: enabled, refresh: action)
                .allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}
