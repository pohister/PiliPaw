import SwiftUI

// Keep the native scroll view, pull gesture and paging trigger. Only mount
// controls near the viewport, reusing them when a row leaves the screen.
struct CommentColumn: NSViewRepresentable {
    let library: Library
    let player: Playback
    var entries: [Comment]
    let limit: Int
    var highlights: [[Comment]]
    @StateObject private var display = CommentDisplay()
    private var unfolded = State(initialValue: Set<Int>())

    func makeNSView(context: Context) -> Surface { Surface() }
    func updateNSView(_ view: Surface, context: Context) {
        var rendered = self
        if display.hasUpdates {
            rendered.entries = entries.map(display.display)
            rendered.highlights = highlights.map { $0.map(display.display) }
        }
        view.update(rendered, expanded: unfolded.wrappedValue, enabled: context.environment.isEnabled, display: display)
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Surface, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 37 else { return nil }
        return CGSize(width: width, height: nsView.measure(width))
    }

    final class Surface: NSView {
        private var column: CommentColumn?
        private var display: CommentDisplay?
        private var expanded = Set<Int>()
        private var enabled = true
        private let label = PlainComment.TextButton().label
        private var sizes: [PlainComment.Size] = []
        private var offsets: [CGFloat] = [0]
        private var measuredWidth: CGFloat = 0
        private var active = [Int: PlainComment.Row]()
        private var spare = [PlainComment.Row]()
        private let keys = SocialInput.Target()
        private weak var clip: NSClipView?
        private var refresh = true
        private var mounted = 0..<0

        override var isFlipped: Bool { true }
        override init(frame: NSRect) {
            super.init(frame: frame)
            keys.input = SocialInput(jump: { [weak self] in self?.jump($0) })
            addSubview(keys)
        }
        required init?(coder: NSCoder) { fatalError() }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let clip {
                NotificationCenter.default.removeObserver(self, name: NSView.boundsDidChangeNotification, object: clip)
            }
            clip = window == nil ? nil : enclosingScrollView?.contentView
            if let clip {
                clip.postsBoundsChangedNotifications = true
                NotificationCenter.default.addObserver(self, selector: #selector(scrolled),
                    name: NSView.boundsDidChangeNotification, object: clip)
            }
            needsLayout = true
        }

        func update(_ next: CommentColumn, expanded: Set<Int>, enabled: Bool, display: CommentDisplay) {
            self.display = display
            #if SCROLL_CHECK
                let start = CACurrentMediaTime()
                defer { ScrollTrace.event("column", start) }
            #endif
            if let old = column, old.limit == next.limit {
                let common = min(sizes.count, next.entries.count)
                sizes.removeLast(sizes.count - common)
                offsets.removeLast(offsets.count - common - 1)
                for i in 0..<common {
                    let entry = next.entries[i]
                    if old.entries[i] != entry || old.highlights[i] != next.highlights[i]
                        || self.expanded.contains(entry.id) != expanded.contains(entry.id) {
                        sizes[i] = PlainComment.Row.size(entry: entry, highlights: next.highlights[i], width: measuredWidth,
                                                       limit: next.limit, expanded: expanded.contains(entry.id), label: label)
                    }
                    offsets[i + 1] = offsets[i] + sizes[i].height
                }
            } else {
                sizes.removeAll(keepingCapacity: true)
                offsets = [0]
            }
            self.expanded = expanded
            self.enabled = enabled
            column = next
            refresh = true
            needsLayout = true
        }

        func measure(_ width: CGFloat) -> CGFloat {
            guard let column else { return 0 }
            if measuredWidth != width {
                offsets = [0]
                sizes.removeAll(keepingCapacity: true)
                measuredWidth = width
                refresh = true
            }
            #if SCROLL_CHECK
                let start = CACurrentMediaTime()
                defer { ScrollTrace.event("measure", start) }
            #endif
            for i in sizes.count..<column.entries.count {
                let entry = column.entries[i]
                let size = PlainComment.Row.size(entry: entry, highlights: column.highlights[i], width: width,
                                                 limit: column.limit, expanded: expanded.contains(entry.id), label: label)
                sizes.append(size)
                offsets.append(offsets[i] + size.height)
            }
            return max(0, offsets.last! - 14)
        }

        private func index(at y: CGFloat) -> Int {
            var lo = 0, hi = sizes.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if offsets[mid + 1] > y { hi = mid } else { lo = mid + 1 }
            }
            return lo
        }

        private func jump(_ direction: Int) {
            guard let clip, !sizes.isEmpty else { return }
            let index = index(at: visibleRect.minY + 1) + direction
            guard index < sizes.count else { return }
            let origin = convert(.zero as NSPoint, to: clip.documentView)
            clip.scroll(to: NSPoint(x: 0, y: index < 0 ? 0 : origin.y + offsets[index]))
            enclosingScrollView?.reflectScrolledClipView(clip)
        }

        override func layout() {
            super.layout()
            guard bounds.width > 37 else { return }
            _ = measure(bounds.width)
            keys.frame = bounds
            scrolled()
        }

        @objc private func scrolled() {
            guard let column, let display, let clip, measuredWidth == bounds.width, sizes.count == column.entries.count else { return }
            // The sidebar can be pre-mounted just outside its horizontal clip.
            // Its local viewport still defines the rows needed for a swipe.
            let rect = convert(clip.bounds, from: clip).insetBy(dx: 0, dy: -220)
            let range = index(at: rect.minY)..<min(sizes.count, index(at: rect.maxY) + 1)
            guard refresh || mounted != range else { return }
            #if SCROLL_CHECK
                let start = CACurrentMediaTime()
                defer { ScrollTrace.event("bind", start) }
            #endif
            mounted = range
            for (i, row) in active where !range.contains(i) {
                spare.append(row)
                active.removeValue(forKey: i)
            }
            for i in range {
                guard refresh || active[i] == nil else { continue }
                let entry = column.entries[i]
                let row: PlainComment.Row
                if let current = active[i] { row = current }
                else if let slot = spare.firstIndex(where: { $0.matches(entry) }) {
                    row = spare.remove(at: slot)
                } else if spare.count > 3 {
                    row = spare.removeFirst()
                } else {
                    row = PlainComment.Row()
                }
                display.prepare(entry)
                for reply in column.highlights[i] { display.prepare(reply) }
                let id = entry.id
                let player = column.player, library = column.library
                let binding = column.unfolded.projectedValue
                let aid = player.aid
                let model = PlainComment(actions: PlainComment.actions(library: library, player: player, entry: entry),
                    player: player, display: display, highlights: column.highlights[i], limit: column.limit, expanded: expanded.contains(id),
                    toggle: { binding.wrappedValue.formSymmetricDifference([id]) },
                    open: { library.show(.replies(aid, $0), player: player) })
                row.update(model, size: sizes[i], enabled: enabled)
                row.frame = NSRect(x: 0, y: offsets[i], width: bounds.width, height: sizes[i].height)
                if row.superview == nil { addSubview(row) }
                row.isHidden = false
                active[i] = row
            }
            for row in spare where !row.isHidden { row.isHidden = true }
            refresh = false
        }
    }
}
