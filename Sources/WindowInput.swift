import AppKit
import WebKit

extension NSWindow {
    func inputView<T: NSView>(_ type: T.Type, where matches: (T) -> Bool = { _ in true }) -> T? {
        func find(_ view: NSView) -> T? {
            guard !view.isHidden else { return nil }
            if let target = view as? T, !target.visibleRect.isEmpty, matches(target) { return target }
            for child in view.subviews {
                if let result = find(child) { return result }
            }
            return nil
        }
        return contentView.flatMap(find)
    }

    var editingText: Bool {
        (firstResponder as? NSTextView)?.isEditable == true
    }

    // Prefer the scrolling pane under the pointer, never scroll the app sidebar.
    private func jumpToEdge(bottom: Bool) -> Bool {
        var best: NSScrollView?
        var score: CGFloat = 0
        let mouse = mouseLocationOutsideOfEventStream
        func visit(_ view: NSView) {
            guard !view.isHidden, !view.visibleRect.isEmpty else { return }
            if let scroll = view as? NSScrollView, let document = scroll.documentView,
               document.bounds.height > scroll.contentView.bounds.height,
               !(document is NSOutlineView), !(document is NSTextView) {
                let visible = scroll.visibleRect
                let area = visible.width * visible.height
                let value = area + (visible.contains(scroll.convert(mouse, from: nil)) ? 1e9 : 0)
                if value > score { score = value; best = scroll }
                return
            }
            for subview in view.subviews { visit(subview) }
        }
        if let root = contentView { visit(root) }
        guard let best, let doc = best.documentView else { return false }
        let clip = best.contentView
        let start = -best.contentInsets.top
        let end = max(start, doc.frame.height - clip.bounds.height + best.contentInsets.bottom)
        clip.scroll(to: .init(x: clip.bounds.minX, y: doc.isFlipped == bottom ? end : start))
        best.reflectScrolledClipView(clip)
        return true
    }

    func browse(_ event: NSEvent, library: Library?) -> Bool {
        guard event.type == .keyDown else { return false }
        if event.keyCode == 53 {
            return !editingText && inputView(VideoScrollView.self)?.handleGridKey(event) == true
        }
        guard let key = BrowseKey.match(event) else { return false }
        let panel = self as? ReadingPanel
        if key == .send || key == .previousComment || key == .nextComment {
            return SocialInput.handle(key.nativeEvent(event), in: self)
        }
        if key == .find || key == .global {
            if event.isARepeat { return true }
            if let text = firstResponder as? NSTextView, text.hasMarkedText() { return false }
            if key == .find {
                let toolbarSearch = toolbar?.items.compactMap { $0 as? NSSearchToolbarItem }.first
                if let library, library.presentation.main === self,
                   toolbarSearch?.searchField.currentEditor() != nil || !library.query.isEmpty {
                    toolbarSearch?.endSearchInteraction()
                    if library.query.isEmpty { library.search = "" }
                    else { library.select(library.section) }
                    return true
                }
                // Multiple filters can be visible together in the following feed.
                if let search = inputView(SearchAnchor.Target.self, where: { $0.focused }) ?? inputView(SearchAnchor.Target.self) {
                    search.toggle?()
                    return true
                }
            }
            guard let library, let main = library.presentation.main else { return false }
            library.presentation.focusMain()
            if let search = main.toolbar?.items.compactMap({ $0 as? NSSearchToolbarItem }).first {
                search.beginSearchInteraction()
                main.makeFirstResponder(search.searchField)
            } else {
                library.presentation.focusSearch.send(key == .find)
            }
            return true
        }
        if key == .back || key == .forward {
            if let text = firstResponder as? NSTextView, text.isEditable {
                guard panel == nil, text.isFieldEditor, !text.hasMarkedText() else { return false }
                makeFirstResponder(nil)
            }
            if event.isARepeat { return true }
            if let web = inputView(WKWebView.self) {
                if key == .forward { web.goForward() } else { web.goBack() }
            } else if let panel {
                if key == .back { panel.requestBack() } else { return false }
            } else { library?.navigate(forward: key == .forward) }
            return true
        }
        guard !editingText else { return false }
        if key == .top || key == .bottom { return jumpToEdge(bottom: key == .bottom) }
        if panel?.isGallery == true {
            return inputView(PhotoCanvas.self)?.keyAction(key, repeated: event.isARepeat) == true
        }
        if (key == .selectAll || key == .remove), panel == nil, let library, library.selecting {
            if key == .selectAll { library.selection = Set(library.items.map(\.id)) }
            else if !event.isARepeat { library.requestRemoval(library.selection) }
            return true
        }
        guard panel?.playbackHost == nil, let grid = inputView(VideoScrollView.self) else { return false }
        switch key {
        case .larger, .smaller, .reset:
            grid.resizeCards(by: key == .larger ? 1 : key == .smaller ? -1 : 0)
            return true
        case .left, .right, .up, .down, .open, .preview:
            return grid.handleGridKey(key.nativeEvent(event))
        default: return false
        }
    }
}

// Give a deliberate rightward swipe from the leading edge the same semantics
// as Esc. Observe both end phases, without consuming vertical scroll events.
struct EdgeReturn {
    private var x: CGFloat?
    private var y: CGFloat = 0
    private var locked = false

    mutating func finished(_ event: NSEvent) -> Bool {
        guard event.hasPreciseScrollingDeltas, event.momentumPhase.isEmpty else { return false }
        if event.phase.contains(.began) {
            x = nil
            guard (0...28).contains(event.locationInWindow.x), InputOptions.gestures,
                  event.modifierFlags.intersection([.command, .option, .shift, .control]).isEmpty else { return false }
            x = 0
            y = 0
            locked = false
        }
        guard let distance = x else { return false }
        if event.phase.contains(.cancelled) { x = nil; return false }
        let delta = distance + event.scrollingDeltaX
        x = delta
        if !locked {
            y += abs(event.scrollingDeltaY)
            if max(abs(delta), y) >= 6 {
                guard delta > y * 1.5 else { x = nil; return false }
                locked = true
            }
        }
        guard event.phase.contains(.ended) else { return false }
        x = nil
        return locked && delta * InputOptions.sensitivity >= 75
    }
}
