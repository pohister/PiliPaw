import Combine
import SwiftUI

// Keep the native scroll view, pull gesture and paging trigger. Only mount
// controls near the viewport, reusing them when a row leaves the screen.
struct CommentColumn: NSViewRepresentable {
    let player: Playback?
    var entries: [Comment]
    let limit: Int
    var highlights: [[Comment]]
    private let depths: [Int]
    private let deepest: Int
    private let actions: (Comment) -> ReplyActions
    private let open: (Comment) -> Void
    @StateObject private var display = CommentDisplay()
    private var unfolded = State(initialValue: Set<Int>())

    init(library: Library, player: Playback, entries: [Comment], limit: Int, highlights: [[Comment]]) {
        self.player = player
        self.entries = entries
        self.limit = limit
        self.highlights = highlights
        depths = []
        deepest = 0
        actions = { PlainComment.actions(library: library, player: player, entry: $0) }
        open = { [aid = player.aid] in library.show(.replies(aid, $0), player: player) }
    }

    init(thread: [ThreadReply], player: Playback?, limit: Int, actions: @escaping (Comment) -> ReplyActions,
         open: @escaping (Comment) -> Void) {
        self.player = player
        self.limit = limit
        self.actions = actions
        self.open = open
        entries = thread.map(\.comment)
        depths = thread.map(\.depth)
        deepest = depths.max() ?? 0
        highlights = Array(repeating: [], count: thread.count)
    }

    private func size(at i: Int, width: CGFloat, expanded: Set<Int>) -> PlainComment.Size {
        let guides = depths.isEmpty ? nil : ReplyGuides(layout: ReplyIndent(width: width, deepest: deepest), depth: depths[i])
        return PlainComment.Row.size(entry: entries[i], highlights: highlights[i], width: width,
                                     limit: limit, expanded: expanded.contains(entries[i].id), guides: guides)
    }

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
        guard let width = proposal.width, width.isFinite, width > CommentHeader.indent else { return nil }
        return CGSize(width: width, height: nsView.measure(width))
    }

    final class Surface: NSView {
        private var column: CommentColumn?
        private var display: CommentDisplay?
        private var expanded = Set<Int>()
        private var enabled = true
        private var sizes: [PlainComment.Size] = []
        private var offsets: [CGFloat] = [0]
        private var measuredWidth: CGFloat = 0
        private var active = [Int: PlainComment.Row]()
        private var spare = [PlainComment.Row]()
        private let keys = SocialInput.Target()
        private weak var clip: NSClipView?
        private var refresh = true
        private var mounted = 0..<0
        private var pendingShift: CGFloat = 0
        private var timing: AnyCancellable?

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
            // A detached thread can appear before its player is ready. Keep
            // timestamp links current without updating on every playback tick.
            if !next.depths.isEmpty && column?.player !== next.player {
                timing = next.player.map { player in
                    player.$ready.combineLatest(player.clock.$duration)
                        .removeDuplicates(by: { $0 == $1 }).dropFirst()
                        .sink { [weak self] _ in
                            self?.refresh = true
                            self?.needsLayout = true
                        }
                }
            }
            if let old = column, !next.depths.isEmpty, old.depths != next.depths, !sizes.isEmpty {
                // New descendants are inserted under their parents. Keep the
                // first visible reply fixed and reuse sizes by ID across moves.
                let first = index(at: visibleRect.minY + 1)
                let keep = next.entries.count > old.entries.count && visibleRect.minY > 0 && first < sizes.count
                let before = keep ? offsets[first] : 0
                let indices = Dictionary(uniqueKeysWithValues: sizes.indices.map { (old.entries[$0].id, $0) })
                let sameLayout = old.limit == next.limit &&
                    ReplyIndent(width: measuredWidth, deepest: old.deepest) == ReplyIndent(width: measuredWidth, deepest: next.deepest)
                let measured = sizes
                offsets = [0]
                sizes = next.entries.indices.map { i in
                    let entry = next.entries[i]
                    if keep && old.entries[first].id == entry.id { pendingShift += offsets[i] - before }
                    let size: PlainComment.Size
                    if sameLayout, let j = indices[entry.id], old.entries[j] == entry, old.depths[j] == next.depths[i],
                       self.expanded.contains(entry.id) == expanded.contains(entry.id) {
                        size = measured[j]
                    } else {
                        size = next.size(at: i, width: measuredWidth, expanded: expanded)
                    }
                    offsets.append(offsets[i] + size.height)
                    return size
                }
            } else if let old = column, old.limit == next.limit {
                let common = min(sizes.count, next.entries.count)
                sizes.removeLast(sizes.count - common)
                offsets.removeLast(offsets.count - common - 1)
                for i in 0..<common {
                    let entry = next.entries[i]
                    if old.entries[i] != entry || old.highlights[i] != next.highlights[i]
                        || self.expanded.contains(entry.id) != expanded.contains(entry.id) {
                        sizes[i] = next.size(at: i, width: measuredWidth, expanded: expanded)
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
                let size = column.size(at: i, width: width, expanded: expanded)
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
            // A long original can fill the viewport before reply 1 is visible.
            let viewport = convert(clip.bounds, from: clip)
            let first = viewport.maxY <= 0 ? -1 : index(at: viewport.minY + 1)
            let index = first + direction
            guard index < sizes.count else { return }
            let origin = convert(.zero as NSPoint, to: clip.documentView)
            clip.scroll(to: NSPoint(x: 0, y: index < 0 ? 0 : origin.y + offsets[index]))
            enclosingScrollView?.reflectScrolledClipView(clip)
        }

        override func layout() {
            super.layout()
            guard bounds.width > CommentHeader.indent else { return }
            _ = measure(bounds.width)
            keys.frame = bounds
            if pendingShift != 0, let clip {
                let y = clip.bounds.minY + pendingShift
                pendingShift = 0
                clip.scroll(to: NSPoint(x: 0, y: y))
                enclosingScrollView?.reflectScrolledClipView(clip)
            }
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
                let binding = column.unfolded.projectedValue
                let model = PlainComment(actions: column.actions(entry), player: column.player,
                    display: display, highlights: column.highlights[i], limit: column.limit, expanded: expanded.contains(id),
                    toggle: { binding.wrappedValue.formSymmetricDifference([id]) },
                    open: column.open)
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
