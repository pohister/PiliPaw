import AppKit
import SwiftUI

// A gesture belongs to the region where it began. Observe without consuming
// events so neither a vertical scroll nor a nested horizontal strip loses phases.
struct SocialTabSwipe: NSViewRepresentable {
    let switchTab: (Int) -> Void

    final class Region: NSView {
        private var distance: CGFloat?
        private var vertical: CGFloat = 0
        private var horizontal = false
        var change: ((Int) -> Void)?
        var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func observe(_ event: NSEvent) {
            guard let window, window === event.window, event.hasPreciseScrollingDeltas,
                  event.momentumPhase.isEmpty else { return }
            if event.phase.contains(.began) {
                distance = nil
                let point = event.locationInWindow
                guard InputOptions.gestures, point.x > 28, window.attachedSheet == nil,
                      event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
                      !isHiddenOrHasHiddenAncestor, visibleRect.intersection(bounds).contains(convert(point, from: nil)),
                      let root = window.contentView else { return }
                let hit = root.hitTest(point)
                if let scroll = (hit as? NSScrollView) ?? hit?.enclosingScrollView,
                    scroll.hasHorizontalScroller || (scroll.documentView?.bounds.width ?? 0) > scroll.contentSize.width + 1 {
                    return
                }
                distance = 0
                vertical = 0
                horizontal = false
            }
            guard let previous = distance else { return }
            if event.phase.contains(.cancelled) {
                distance = nil
                return
            }
            let x = previous + event.scrollingDeltaX
            distance = x
            if !horizontal {
                vertical += abs(event.scrollingDeltaY)
                if max(abs(x), vertical) >= 5 {
                    guard abs(x) > vertical * 1.6 else { distance = nil; return }
                    horizontal = true
                }
            }
            if event.phase.contains(.ended) {
                distance = nil
                guard horizontal, abs(x) * InputOptions.sensitivity >= 40, window.attachedSheet == nil else { return }
                change?(x < 0 ? 1 : -1)
            }
        }
    }
    func makeNSView(context: Context) -> Region {
        let region = Region()
        region.monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak region] event in
            region?.observe(event)
            return event
        }
        return region
    }
    func updateNSView(_ view: Region, context: Context) { view.change = switchTab }
    static func dismantleNSView(_ view: Region, coordinator: ()) {
        if let monitor = view.monitor { NSEvent.removeMonitor(monitor) }
        view.change = nil
    }
}

// Keep the command target in the window containing its editor or comment list.
// A retained but hidden player sidebar must not eat Option-arrow in another tab.
struct SocialInput: NSViewRepresentable {
    var send: (() -> Void)?
    var pasteImage: (() -> Bool)?
    var jump: ((Int) -> Void)?

    final class Target: NSView {
        var input: SocialInput?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    func makeNSView(context: Context) -> Target { Target() }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Target, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: .zero)
    }
    func updateNSView(_ view: Target, context: Context) {
        view.input = context.environment.isEnabled ? self : nil
    }
    static func dismantleNSView(_ view: Target, coordinator: ()) { view.input = nil }

    static func handle(_ event: NSEvent, in window: NSWindow) -> Bool {
        guard event.type == .keyDown, window.attachedSheet == nil, let root = window.contentView else { return false }
        let flags = event.modifierFlags.intersection([.command, .option, .shift, .control])
        let editor = window.firstResponder as? NSTextView
        let submit = flags == .command && (event.keyCode == 36 || event.keyCode == 76)
        let previous = event.specialKey == .upArrow
        let paste = flags == .command && event.keyCode == 9
        if submit || paste {
            guard let editor, editor.isEditable, !editor.hasMarkedText() else { return false }
        } else {
            guard flags == .option, previous || event.specialKey == .downArrow, editor?.isEditable != true else { return false }
        }
        func dispatch(_ view: NSView) -> Bool {
            guard !view.isHidden else { return false }
            if let target = view as? Target, !target.visibleRect.isEmpty, let input = target.input {
                if paste { return !event.isARepeat && input.pasteImage?() == true }
                if submit, let send = input.send {
                    if !event.isARepeat { send() }
                    return true
                }
                if !submit, let jump = input.jump {
                    jump(previous ? -1 : 1)
                    return true
                }
            }
            return view.subviews.contains(where: dispatch)
        }
        return dispatch(root)
    }
}

struct CommentSteps: ViewModifier {
    let entries: [Comment]
    let startAtComments: Bool
    // Track the first visible row without publishing scroll changes to the feed.
    private final class Cursor: ObservableObject {
        var first: Int?
        var positioned = false
    }
    @StateObject private var cursor = Cursor()

    func body(content: Content) -> some View {
        ScrollViewReader { proxy in
            content
                // Wait for both the full post and its first comment page. A later
                // refresh, sort, or vote must not pull the user back down.
                .onChange(of: startAtComments, initial: true) { _, ready in
                    guard ready, !cursor.positioned else { return }
                    cursor.positioned = true
                    proxy.scrollTo(DiscussionAnchor.comments, anchor: .top)
                }
                .onScrollTargetVisibilityChange(idType: Int.self, threshold: 0.01) { ids in
                    cursor.first = ids.first
                }
                .background {
                    if !entries.isEmpty {
                        SocialInput(jump: { direction in
                            let current = entries.firstIndex { $0.id == cursor.first } ?? -1
                            let next = current + direction
                            if entries.indices.contains(next) {
                                proxy.scrollTo(entries[next].id, anchor: .top)
                            } else if next < 0 {
                                proxy.scrollTo(DiscussionAnchor.top, anchor: .top)
                            }
                        })
                    }
                }
        }
    }
}
