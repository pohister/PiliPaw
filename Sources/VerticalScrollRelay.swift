import SwiftUI

// A control above the scroll view or an embedded horizontal strip can be
// outside its vertical responder chain. Only bridge those specific regions.
struct VerticalScrollRelay: NSViewRepresentable {
    final class Region: NSView {
        var monitor: Any?
        private weak var destination: NSScrollView?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        private func verticalPage(at point: NSPoint) -> NSScrollView? {
            guard visibleRect.contains(convert(point, from: nil)), !isHiddenOrHasHiddenAncestor else { return nil }
            // A horizontal strip lives in the document of its outer scroll view.
            if let outer = enclosingScrollView, outer.hasVerticalScroller { return outer }
            // A safe-area bar is a sibling of the scroll view that extends under it.
            func page(in view: NSView) -> NSScrollView? {
                guard !view.isHidden, view.bounds.contains(view.convert(point, from: nil)) else { return nil }
                if let page = view as? NSScrollView, page.hasVerticalScroller { return page }
                for child in view.subviews.reversed() {
                    if let page = page(in: child) { return page }
                }
                return nil
            }
            return window?.contentView.flatMap(page)
        }

        func handle(_ event: NSEvent) -> NSEvent? {
            guard let window, event.window === window, window.attachedSheet == nil else { return event }
            if event.phase.contains(.mayBegin) {
                destination = nil
                return event
            }
            let discrete = event.phase.isEmpty && event.momentumPhase.isEmpty
            if discrete || event.phase.contains(.began) {
                destination = nil
                guard abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX),
                      let page = verticalPage(at: event.locationInWindow) else { return event }
                if !discrete { destination = page }
                page.scrollWheel(with: event)
                return nil
            }
            guard let page = destination, page.window === window else { return event }
            page.scrollWheel(with: event)
            if event.phase.contains(.cancelled) || event.momentumPhase.contains(.ended) { destination = nil }
            return nil
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Region, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: .zero)
    }

    func makeNSView(context: Context) -> Region {
        let region = Region()
        region.monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak region] event in
            guard let region else { return event }
            return region.handle(event)
        }
        return region
    }
    func updateNSView(_ view: Region, context: Context) {}
    static func dismantleNSView(_ view: Region, coordinator: ()) {
        if let monitor = view.monitor { NSEvent.removeMonitor(monitor) }
        view.monitor = nil
    }
}
