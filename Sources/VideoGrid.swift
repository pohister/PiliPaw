import AppKit
import Combine
import SwiftUI

// Both the AppKit grid and the SwiftUI timeline draw one live material
// between the scroll content and the toolbar, including any filter rows.
struct FeedToolbarMaterial: NSViewRepresentable {
    static let reach: CGFloat = 48

    // The first row must stay sharp at rest. Touch the backing view only
    // while the first 12 points of padding are passing under the header.
    @MainActor final class Visibility: ObservableObject {
        weak var backdrop: Backdrop? {
            didSet { backdrop?.alphaValue = opacity }
        }
        private var opacity: CGFloat = 0
        func scrolled(to distance: CGFloat) {
            let value = min(1, max(0, distance / 12))
            guard value != opacity else { return }
            opacity = value
            backdrop?.alphaValue = value
        }
    }
    let visibility: Visibility

    final class Backdrop: NSVisualEffectView {
        // AppKit stretches the transparent end of a capped mask on this
        // material. Draw at the real header height and stretch only across.
        override func layout() {
            super.layout()
            let height = bounds.height
            guard height > 0, maskImage?.size.height != height else { return }
            maskImage = NSImage(size: NSSize(width: 2, height: height), flipped: true) { rect in
                let opacity: [CGFloat] = [1, 0.985, 0.935, 0.83, 0.68, 0.5, 0.32, 0.17, 0.065, 0.015, 0]
                guard let gradient = NSGradient(colors: opacity.map { .black.withAlphaComponent($0) }) else { return false }
                gradient.draw(from: CGPoint(x: 0, y: rect.height - reach - 12),
                              to: CGPoint(x: 0, y: rect.height), options: .drawsBeforeStartingLocation)
                return true
            }
        }

        private var previousSeparator: NSTitlebarSeparatorStyle?
        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if let previousSeparator { window?.titlebarSeparatorStyle = previousSeparator }
            previousSeparator = newWindow?.titlebarSeparatorStyle
            newWindow?.titlebarSeparatorStyle = .none
            super.viewWillMove(toWindow: newWindow)
        }
    }

    func makeNSView(context: Context) -> Backdrop {
        let view = Backdrop()
        view.material = .headerView
        view.state = .active
        view.blendingMode = .withinWindow
        visibility.backdrop = view
        return view
    }

    func updateNSView(_ view: Backdrop, context: Context) {}
}

// A profile window shares playback and bookmarks with the feed, but owns
// its own paging, scroll position and clicks even during multi-selection.
struct SpaceGridPage {
    final class Position {
        var target: String?
        var offset: CGFloat = 0
    }
    let videos: [Video]
    let position: Position
    let more: Bool
    let load: @MainActor () -> Void
}

struct VideoGrid: NSViewRepresentable {
    @ObservedObject var library: Library
    @AppStorage("coverResolution") private var coverResolution = 1
    @AppStorage("recommendationRetain") private var retain = true
    @AppStorage("savedRcmdTip") private var showTip = true
    var topInset: CGFloat = 0
    var toolbar: FeedToolbarMaterial.Visibility?
    var space: SpaceGridPage?

    func makeNSView(context: Context) -> VideoScrollView {
        let view = VideoScrollView(library: library)
        view.toolbar = toolbar
        return view
    }
    func updateNSView(_ view: VideoScrollView, context: Context) {
        if view.contentInsets.top != topInset {
            view.contentInsets = NSEdgeInsets(top: topInset, left: 0, bottom: 0, right: 0)
        }
        let minimum: CGFloat = library.columns == 1 ? 180 : library.columns == 2 ? 295 : 231
        let resolution = coverResolution == 0 ? 320 : coverResolution == 2 ? 1280 : library.columns == 2 ? 800 : 640
        let marker = space == nil && retain && showTip ? library.previousStart : nil
        view.apply(minimumWidth: minimum, resolution: resolution, space: space, marker: marker)
    }
    static func dismantleNSView(_ view: VideoScrollView, coordinator: ()) { view.stop() }
}

struct VideoGridLayout {
    let columns: Int
    let width: CGFloat
    let marker: Int?
    private(set) var rows = [CGFloat]()
    private(set) var height: CGFloat = 16

    init(width available: CGFloat, minimum: CGFloat, videos: [Video], marker: Int? = nil) {
        let usable = max(1, available - 44)
        let count = max(1, Int((usable + 18) / (minimum + 18)))
        let w = floor((usable - CGFloat(count - 1) * 18) / CGFloat(count))
        width = w
        columns = count
        self.marker = marker
        let slots = videos.count + (marker == nil ? 0 : 1)
        for start in stride(from: 0, to: slots, by: count) {
            rows.append(height)
            let range = videoIndex(at: start)..<videoIndex(at: min(slots, start + count))
            height += Self.coverHeight(w, videos[range].contains(where: \.season)) + 86
        }
    }
    // The refresh card occupies a grid slot but never participates in paging or selection.
    func videoIndex(at slot: Int) -> Int {
        slot > (marker ?? Int.max) ? slot - 1 : slot
    }
    func slot(for index: Int) -> Int {
        index >= (marker ?? Int.max) ? index + 1 : index
    }
    static func coverHeight(_ w: CGFloat, _ portrait: Bool) -> CGFloat {
        (portrait ? w * 4 / 3 : w * 9 / 16).rounded()
    }
    func frame(_ index: Int, _ portrait: Bool) -> CGRect {
        CGRect(
            x: 22 + CGFloat(index % columns) * (width + 18), y: rows[index / columns],
            width: width, height: Self.coverHeight(width, portrait) + 65)
    }
    func row(at y: CGFloat) -> Int {
        var a = 0
        var b = rows.count
        while a < b {
            let m = (a + b) / 2
            if rows[m] <= y { a = m + 1 } else { b = m }
        }
        return max(0, a - 1)
    }
}

private final class VideoDocument: NSView {
    override var isFlipped: Bool { true }
    override func mouseDown(with event: NSEvent) {
        if (enclosingScrollView as? VideoScrollView)?.dismissGridOverlay() == true { return }
        super.mouseDown(with: event)
    }
    // One highlight follows the hit-tested button, independent of cell reuse.
    private let hover = CALayer()
    private var pointer: NSPoint?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        hover.name = "VideoGrid.hover"
        hover.cornerRadius = 18
        hover.borderWidth = 1
        hover.cornerCurve = .continuous
        hover.isHidden = true
        hover.zPosition = -1
        layer?.addSublayer(hover)
        updateTint()
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
                                      owner: self, userInfo: nil))
    }
    required init?(coder: NSCoder) { fatalError() }
    private func updateTint() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let accent = NSColor(Color.bili)
            let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            hover.backgroundColor = accent.withAlphaComponent(dark ? 0.18 : 0.10).cgColor
            hover.borderColor = accent.withAlphaComponent(0.44).cgColor
        }
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateTint()
    }
    override func mouseEntered(with event: NSEvent) {
        pointer = event.locationInWindow
        syncHover()
    }
    override func mouseMoved(with event: NSEvent) {
        pointer = event.locationInWindow
        syncHover()
    }
    override func mouseExited(with event: NSEvent) {
        pointer = nil
        syncHover()
    }
    func syncHover() {
        guard let pointer, let clip = superview else {
            if !hover.isHidden { hover.isHidden = true }
            return
        }
        let point = clip.convert(pointer, from: nil)
        guard clip.bounds.contains(point), point.y >= clip.bounds.minY + (enclosingScrollView?.contentInsets.top ?? 0),
              let cell = hitTest(point) as? NSButton else {
            hover.isHidden = true
            return
        }
        let thumbnail = (cell as? GridButton)?.thumbnailFrame ?? cell.frame
        guard thumbnail.contains(convert(point, from: clip)) else {
            hover.isHidden = true
            return
        }
        let rect = thumbnail.insetBy(dx: -4, dy: -4)
        guard hover.isHidden || hover.frame != rect else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hover.frame = rect
        hover.isHidden = false
        CATransaction.commit()
    }
}

final class VideoScrollView: NSScrollView {
    weak var toolbar: FeedToolbarMaterial.Visibility?
    private let library: Library
    private var space: SpaceGridPage?
    private weak var follows: CreatorFollows?
    private var followObservation: AnyCancellable?
    fileprivate var isSpace: Bool { space != nil }
    fileprivate var selecting: Bool { space == nil && library.selecting }
    fileprivate var watchLater: Bool { space == nil && library.section == .later && library.query.isEmpty }
    private let canvas = VideoDocument()
    private var metrics: VideoGridLayout?
    private var marker: Int?
    private var refreshCard: NSButton?
    private var cards = [Int: GridButton]()
    private var spare = [GridButton]()
    private var coverLink: CADisplayLink?
    private var lastRange: Range<Int> = 0..<0
    private var videos = [Video]()
    private var columnsMinimum: CGFloat = 0
    private var coverWidth = 0
    private var fitted: CGFloat = 0
    private var pendingTop: String?
    private var lastTop: String?
    private var binding = false
    private var suspended = false
    private let pager = PageTrigger()
    private let footer = NSHostingView(rootView: GridFooter(library: nil))
    private var footerHeight: CGFloat = 0
    private let focusRing = CALayer()
    private var cursor: Int?
    private var quickLook: NSHostingView<GridQuickLook>?
    private var pinch: CGFloat = 0
    private var swipe: CardSwipe?
    private var actions: NSView?

    init(library: Library) {
        self.library = library
        super.init(frame: .zero)
        // SwiftUI supplies the full toolbar + optional filter bar height.
        // AppKit's automatic adjustment accounts for the window toolbar alone.
        automaticallyAdjustsContentInsets = false
        drawsBackground = false
        hasVerticalScroller = true
        autohidesScrollers = true
        hasHorizontalScroller = false
        horizontalScrollElasticity = .none
        verticalScrollElasticity = .allowed
        documentView = canvas
        focusRing.name = "VideoGrid.cursor"
        focusRing.borderColor = NSColor(Color.bili).cgColor
        focusRing.borderWidth = 3
        focusRing.cornerRadius = 15
        focusRing.isHidden = true
        canvas.layer?.addSublayer(focusRing)
        footer.sizingOptions = []
        canvas.addSubview(footer)
        contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(moved), name: NSView.boundsDidChangeNotification, object: contentView)
        contentView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(clipResized), name: NSView.frameDidChangeNotification, object: contentView)
        NotificationCenter.default.addObserver(
            self, selector: #selector(started), name: NSScrollView.willStartLiveScrollNotification, object: self)
        NotificationCenter.default.addObserver(
            self, selector: #selector(ended), name: NSScrollView.didEndLiveScrollNotification, object: self)
    }
    required init?(coder: NSCoder) { fatalError() }
    func stop() {
        suspended = true
        followObservation = nil
        dismissGridOverlay()
        coverLink?.invalidate()
        coverLink = nil
        pager.reset()
        NotificationCenter.default.removeObserver(self)
        for cell in cards.values { cell.recycle() }
    }
    override func layout() {
        super.layout()
        if !videos.isEmpty && !binding { arrange() }
        if let quickLook { quickLook.frame = overlayFrame }
    }
    func apply(minimumWidth: CGFloat, resolution: Int, space: SpaceGridPage?, marker: Int?) {
        self.space = space
        let source = space == nil ? library.feedFollows : library.creatorFollows
        if follows !== source {
            follows = source
            followObservation = source.$changed.dropFirst().sink { [weak self] ids in
                guard let self, let source = self.follows else { return }
                for cell in self.cards.values { cell.refreshFollow(ids, from: source) }
            }
        }
        let items = space?.videos ?? library.items
        let target = space == nil ? library.scrollTarget : space?.position.target
        let reset = videos.first?.id != items.first?.id || lastTop != target
        if reset {
            pendingTop = target
            pager.reset()
        }
        if items != videos || minimumWidth != columnsMinimum || self.marker != marker {
            fitted = 0
            if let cursor, reset || !items.indices.contains(cursor) || items[cursor].id != videos[cursor].id {
                self.cursor = nil
                dismissGridOverlay()
            }
            if actions != nil || swipe != nil { clearSwipe() }
        }
        if selecting { dismissGridOverlay() }
        if let swipe, swipe.section != library.section || swipe.folder != library.folder || !library.query.isEmpty {
            clearSwipe()
        }
        self.marker = marker
        videos = items
        coverWidth = resolution
        columnsMinimum = minimumWidth
        footerHeight = space == nil && library.error != nil ? 52 : 0
        footer.rootView = GridFooter(library: space == nil ? library : nil)
        footer.isHidden = space != nil || (!library.loading && library.error == nil)
        arrange(reset: reset, refresh: true)
    }
    private func arrange(reset: Bool = false, refresh: Bool = false) {
        let w = contentView.bounds.width
        guard !suspended, !videos.isEmpty, w > 44 else { return }
        let reflow = fitted != w
        guard refresh || reflow || pendingTop != nil else { return }
        binding = true
        let oldTop = reset ? nil : lastTop
        if reflow {
            clearSwipe()
            fitted = w
            metrics = VideoGridLayout(width: w, minimum: columnsMinimum, videos: videos, marker: marker)
            placeRefreshCard()
        }
        guard let metrics else {
            binding = false
            return
        }
        if space == nil, library.section == .home, library.query.isEmpty {
            let height = max(0, contentView.bounds.height - contentInsets.top)
            let count = (metrics.row(at: height) + 1) * metrics.columns
            library.homeCovers = (min(12, count), coverWidth)
        }
        let size = CGSize(width: w, height: metrics.height + footerHeight)
        if canvas.frame.size != size { canvas.setFrameSize(size) }
        // Fit the spinner in the existing row gap. Busy state never moves the last row.
        let h = max(footerHeight, 21)
        footer.frame = CGRect(x: 0, y: size.height - h, width: w, height: h)
        if reset || pendingTop != nil || (reflow && oldTop != nil) {
            let id = pendingTop ?? oldTop
            let index = id.flatMap { target in videos.firstIndex(where: { $0.id == target }) } ?? 0
            let offset = id != nil && videos[index].id == id ? (space?.position.offset ?? library.scrollOffset) : 0
            let target = metrics.rows[metrics.slot(for: index) / metrics.columns] - 16 - contentInsets.top + offset
            if reset || pendingTop != nil || abs(contentView.bounds.minY - target) > metrics.width * 1.4 {
                let y = min(max(-contentInsets.top, size.height - contentView.bounds.height), target)
                contentView.scroll(to: NSPoint(x: 0, y: y))
                reflectScrolledClipView(contentView)
            }
            pendingTop = nil
        }
        binding = false
        displayCards(refresh: true)
    }
    private func placeRefreshCard() {
        guard let marker, let metrics else {
            refreshCard?.removeFromSuperview()
            refreshCard = nil
            return
        }
        let card = refreshCard ?? NSButton(title: "上次看到这里\n点击刷新", target: self, action: #selector(refreshHome))
        if refreshCard == nil {
            card.isBordered = false
            card.cell?.wraps = true
            card.alignment = .center
            // A single multiline title centers the symbol and both lines as one
            // block. NSButton's imageAbove pins the image to the top of a tall cell.
            let icon = NSTextAttachment()
            icon.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 22, weight: .medium)
                    .applying(.init(paletteColors: [.secondaryLabelColor])))
            let title = NSMutableAttributedString(attachment: icon)
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center
            paragraph.paragraphSpacing = 7
            title.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: 1))
            title.append(NSAttributedString(string: "\n" + card.title,
                attributes: [.font: NSFont.systemFont(ofSize: 14, weight: .medium),
                             .foregroundColor: NSColor.secondaryLabelColor]))
            card.setAccessibilityLabel("上次看到这里，点击刷新")
            card.attributedTitle = title
            card.wantsLayer = true
            card.layer?.backgroundColor = CGColor(gray: 0.5, alpha: 0.11)
            card.layer?.cornerRadius = 12
            canvas.addSubview(card)
            refreshCard = card
        }
        card.frame = metrics.frame(marker, false)
    }
    @objc private func refreshHome() {
        guard library.canPullRefresh else { return }
        library.refreshHead()
        contentView.scroll(to: NSPoint(x: 0, y: -contentInsets.top))
        reflectScrolledClipView(contentView)
    }
    private var ready: Bool {
        space?.more ?? (library.next != nil && !library.loading && !library.refreshing && library.error == nil)
    }
    private func prepareNextPage() -> PageWarmup? {
        guard let metrics, !suspended, ready, library.items.last?.id == videos.last?.id else { return nil }
        return library.prepareNextPage(coverCount: min(8, metrics.columns * 2), width: coverWidth)
    }
    private func nextPage() {
        guard !suspended, ready else { return }
        if let space { space.load() }
        else if library.items.last?.id == videos.last?.id { library.loadMore() }
    }
    @objc private func started() { pager.phase(true, ready: ready) { [weak self] in self?.nextPage() } }
    @objc private func ended() { pager.phase(false, ready: ready) { [weak self] in self?.nextPage() } }
    @objc private func moved() { displayCards(refresh: false) }
    @objc private func clipResized() {
        // Switching between overlay and legacy scrollbars can resize just the
        // clip view after AppKit has already laid out the surrounding grid.
        if !videos.isEmpty && fitted != contentView.bounds.width { needsLayout = true }
    }
    private func displayCards(refresh: Bool) {
        guard !binding, !suspended, let metrics, !videos.isEmpty, contentView.bounds.height > 0 else { return }
        // AppKit keeps the portion under the glass in its clip bounds. The
        // first unobscured pixel is the anchor for restoration and paging.
        var rect = contentView.bounds
        guard rect.height > contentInsets.top else { return }
        rect.origin.y += contentInsets.top
        rect.size.height -= contentInsets.top
        toolbar?.scrolled(to: rect.minY)
        let top = metrics.row(at: rect.minY + 16)
        let bottom = metrics.row(at: rect.maxY)
        let first = metrics.videoIndex(at: max(0, top - 2) * metrics.columns)
        let end = min(videos.count, metrics.videoIndex(at: (bottom + 4) * metrics.columns))
        let range = first..<end
        let anchor = metrics.videoIndex(at: top * metrics.columns)
        lastTop = videos[anchor].id
        // In a single column the marker's anchor is the video on the next row.
        let anchorRow = metrics.slot(for: anchor) / metrics.columns
        let offset = max(rect.minY + 16, metrics.rows[top]) - metrics.rows[anchorRow]
        if let space {
            space.position.target = lastTop
            space.position.offset = offset
        } else {
            library.scrollTarget = lastTop
            library.scrollOffset = offset
        }
        var endOfPage = metrics.height
        if space == nil, let count = library.freshCount, count < videos.count {
            let row = metrics.slot(for: count) / metrics.columns
            endOfPage = metrics.rows[row]
        }
        let viewport = PageViewport(y: rect.minY, content: endOfPage, height: rect.height)
        var prepare: PageTrigger.Prepare?
        if space == nil { prepare = { [weak self] in self?.prepareNextPage() } }
        pager.update(viewport, ready: ready, prepare: prepare) {
            [weak self] in self?.nextPage()
        }
        // A stationary pointer can cross a card boundary within the same recycled range.
        defer {
            canvas.syncHover()
            if cursor != nil || !focusRing.isHidden { updateCursor() }
        }
        guard refresh || lastRange != range else { return }
        lastRange = range
        #if SCROLL_CHECK
            let start = CACurrentMediaTime()
            defer { ScrollTrace.event("bind", start) }
        #endif
        binding = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer {
            CATransaction.commit()
            binding = false
        }
        for i in cards.keys.filter({ !range.contains($0) }) {
            if let cell = cards.removeValue(forKey: i) {
                cell.recycle()
                spare.append(cell)
            }
        }
        for i in range {
            if !refresh && cards[i] != nil { continue }
            let item = videos[i]
            let cell: GridButton
            if let old = cards[i] {
                cell = old
            } else {
                if let available = spare.popLast() {
                    cell = available
                } else {
                    cell = GridButton(library: library, grid: self)
                    canvas.addSubview(cell)
                }
                cards[i] = cell
            }
            follows?.request(item)
            cell.apply(item, frame: metrics.frame(metrics.slot(for: i), item.season), resolution: coverWidth,
                       followed: follows?.isFollowing(item) == true)
        }
        if refresh && top == 0 {
            // Two rows above, three below and one partial row. A short first
            // page can otherwise allocate all these controls during a flick.
            let rowHeight = VideoGridLayout.coverHeight(metrics.width, false) + 86
            let capacity = (Int(ceil(rect.height / rowHeight)) + 6) * metrics.columns
            let hasNext = space?.more ?? (library.next != nil)
            let target = hasNext ? capacity : min(videos.count, capacity)
            if cards.count + spare.count < target {
                DispatchQueue.main.async { [weak self] in self?.reserveCards(target) }
            }
        }
    }
    private func reserveCards(_ target: Int) {
        guard !suspended else { return }
        while cards.count + spare.count < target {
            let cell = GridButton(library: library, grid: self)
            cell.isHidden = true
            canvas.addSubview(cell)
            spare.append(cell)
        }
    }

    // First-time layer uploads can cost a millisecond per cover even after
    // background decoding. Prioritize visible cells and bound work per tick.
    fileprivate func scheduleCovers() {
        guard !suspended, coverLink == nil else { return }
        let link = displayLink(target: self, selector: #selector(deliverCovers))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        coverLink = link
    }
    @objc private func deliverCovers() {
        let viewport = contentView.bounds
        // Core Animation can defer uploads until commit. Time spent in the
        // setter alone does not account for the batch cost.
        var remaining = 3
        for visible in [true, false] {
            for i in lastRange {
                guard let cell = cards[i], cell.pendingCover != nil, cell.frame.intersects(viewport) == visible else { continue }
                guard remaining > 0 else { return }
                cell.publishCover()
                remaining -= 1
            }
        }
        coverLink?.invalidate()
        coverLink = nil
    }
}

extension VideoScrollView {
    private var overlayFrame: CGRect {
        convert(contentView.bounds, from: contentView)
            .divided(atDistance: contentInsets.top, from: isFlipped ? .minYEdge : .maxYEdge).remainder
    }

    @discardableResult fileprivate func dismissGridOverlay() -> Bool {
        let shown = quickLook != nil || actions != nil
        quickLook?.removeFromSuperview()
        quickLook = nil
        clearSwipe()
        return shown
    }

    fileprivate func clearCursor() {
        cursor = nil
        updateCursor()
    }

    private func updateCursor() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if let cursor, let item = cards[cursor] {
            focusRing.frame = item.thumbnailFrame.insetBy(dx: -4, dy: -4)
            focusRing.isHidden = false
        } else {
            focusRing.isHidden = true
        }
    }

    private func showPreview(_ video: Video) {
        let view = GridQuickLook(video: video, close: { [weak self] in
            self?.dismissGridOverlay()
        }, open: { [weak self] in
            self?.dismissGridOverlay()
            self?.library.open(video)
        })
        if let quickLook {
            quickLook.rootView = view
        } else {
            let host = NSHostingView(rootView: view)
            host.sizingOptions = []
            host.frame = overlayFrame
            addSubview(host)
            quickLook = host
        }
    }

    private func card(at point: CGPoint) -> Int? {
        guard overlayFrame.contains(convert(point, from: nil)) else { return nil }
        let position = canvas.convert(point, from: nil)
        return cards.first(where: { $0.value.frame.contains(position) })?.key
    }

    func handleGridKey(_ event: NSEvent) -> Bool {
        guard !suspended, let metrics, !videos.isEmpty, !isHiddenOrHasHiddenAncestor,
              event.type == .keyDown, event.modifierFlags.intersection([.command, .shift, .control, .option]).isEmpty
        else { return false }
        switch event.keyCode {
        case 53: return dismissGridOverlay()
        case 36, 76, 49: if event.isARepeat { return true }
        case 123...126: break
        default: return false
        }
        clearSwipe()
        let page = contentView.bounds.divided(atDistance: contentInsets.top, from: .minYEdge).remainder
        let top = metrics.videoIndex(at: metrics.row(at: page.minY + 16) * metrics.columns)
        let selected = cursor.flatMap { i in cards[i]?.frame.intersects(page) == true ? i : nil }
        var next = selected ?? window.flatMap { card(at: $0.mouseLocationOutsideOfEventStream) } ?? top
        if let selected {
            switch event.keyCode {
            case 123: next = max(0, selected - 1)
            case 124: next = min(videos.count - 1, selected + 1)
            case 125, 126:
                let step = event.keyCode == 125 ? metrics.columns : -metrics.columns
                var slot = metrics.slot(for: selected) + step
                if slot == metrics.marker {
                    // Preserve the column across the non-video home marker when possible.
                    slot += metrics.columns == 1 ? step : (slot % metrics.columns == 0 ? 1 : -1)
                }
                if slot >= 0, slot / metrics.columns < metrics.rows.count {
                    next = min(videos.count - 1, metrics.videoIndex(at: slot))
                }
            default: break
            }
        }
        cursor = next
        let item = videos[next]
        let frame = metrics.frame(metrics.slot(for: next), item.season)
        if !page.contains(frame) {
            let y = frame.minY < page.minY || frame.height > page.height
                ? frame.minY - 12 - contentInsets.top : frame.maxY + 12 - contentView.bounds.height
            contentView.scroll(to: CGPoint(x: 0, y: max(-contentInsets.top, min(y, metrics.height - contentView.bounds.height))))
            reflectScrolledClipView(contentView)
        }
        updateCursor()
        if event.keyCode == 36 || event.keyCode == 76 || (selecting && event.keyCode == 49) {
            dismissGridOverlay()
            if selecting { cards[next]?.performClick(nil) } else { library.open(item) }
        } else if event.keyCode == 49 {
            if quickLook == nil { showPreview(item) } else { dismissGridOverlay() }
        } else if quickLook != nil {
            showPreview(item)
        }
        return true
    }

    func resizeCards(by step: Int) {
        let sizes = [1, 0, 2] // Compact, standard, wide.
        let current = sizes.firstIndex(of: library.columns) ?? 1
        let next = step == 0 ? 0 : sizes[min(2, max(0, current + step))]
        guard next != library.columns else { return }
        pendingTop = lastTop
        library.columns = next
    }

    override func magnify(with event: NSEvent) {
        guard InputOptions.gestures, quickLook == nil, window?.attachedSheet == nil else {
            super.magnify(with: event)
            return
        }
        if event.phase.contains(.began) { pinch = 0 }
        if event.phase.contains(.cancelled) {
            pinch = 0
            return
        }
        pinch += event.magnification * InputOptions.sensitivity
        if abs(pinch) >= 0.20 {
            resizeCards(by: pinch > 0 ? 1 : -1)
            pinch = 0
        }
        if event.phase.contains(.ended) { pinch = 0 }
    }

    // Only track a swipe that began on a card within a removable collection.
    private struct CardSwipe {
        let index: Int
        let wasOpen: Bool
        let section: SectionID
        let folder: Int?
        var x: CGFloat = 0
        var y: CGFloat = 0
        var horizontal = false
        var forwardedStart = false
    }

    private func clearSwipe() {
        actions?.removeFromSuperview()
        actions = nil
        swipe = nil
    }

    override func scrollWheel(with event: NSEvent) {
        if quickLook != nil { return }
        guard event.hasPreciseScrollingDeltas else {
            clearSwipe()
            super.scrollWheel(with: event)
            return
        }
        if !event.momentumPhase.isEmpty {
            if swipe?.horizontal != true { super.scrollWheel(with: event) }
            return
        }
        if event.phase.contains(.began) {
            let old = actions == nil ? nil : swipe?.index
            if !isSpace, !selecting, library.query.isEmpty,
               [.later, .saved, .favorites].contains(library.section), InputOptions.gestures,
               event.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty,
               let i = card(at: event.locationInWindow) {
                if old != i { clearSwipe() }
                swipe = CardSwipe(index: i, wasOpen: old == i, section: library.section, folder: library.folder)
            } else {
                clearSwipe()
            }
        }
        guard var drag = swipe else {
            super.scrollWheel(with: event)
            return
        }
        if !event.phase.intersection([.ended, .cancelled]).isEmpty {
            if !drag.horizontal {
                super.scrollWheel(with: event)
                return
            }
            let reveal = event.phase.contains(.cancelled) ? drag.wasOpen : (drag.wasOpen ? drag.x < 28 : drag.x < -34)
            if reveal {
                showActions(drag.index, fraction: 1)
            } else {
                actions?.removeFromSuperview()
                actions = nil
            }
            if drag.forwardedStart { super.scrollWheel(with: event) }
            return
        }
        guard !event.phase.intersection([.began, .changed]).isEmpty else {
            super.scrollWheel(with: event)
            return
        }
        drag.x += event.scrollingDeltaX * InputOptions.sensitivity
        drag.y += abs(event.scrollingDeltaY) * InputOptions.sensitivity
        if !drag.horizontal {
            if max(abs(drag.x), drag.y) < 4 {
                drag.forwardedStart = true
                swipe = drag
                super.scrollWheel(with: event)
                return
            }
            guard abs(drag.x) > 1.4 * drag.y else {
                clearSwipe()
                super.scrollWheel(with: event)
                return
            }
            drag.horizontal = true
        }
        swipe = drag
        showActions(drag.index, fraction: (drag.wasOpen ? 1 : 0) - drag.x / 85)
    }

    private func showActions(_ index: Int, fraction: CGFloat) {
        guard let cell = cards[index], videos.indices.contains(index) else {
            clearSwipe()
            return
        }
        if fraction <= 0 {
            actions?.removeFromSuperview()
            actions = nil
            return
        }
        let cover = cell.thumbnailFrame
        let width = min(136, cover.width)
        let view: NSView
        if let actions {
            view = actions
        } else {
            let video = videos[index]
            let from = library.section == .favorites ? library.folder : nil
            let panel = GridActions(
                manageLabel: video.aid == nil ? "加入队列" : from == nil ? "收藏" : "复制或移动",
                manageIcon: video.aid == nil ? "text.badge.plus" : from == nil ? "star" : "folder",
                manage: { [weak self] in
                    guard let self else { return }
                    clearSwipe()
                    if let aid = video.aid {
                        library.show(.favorite([aid], from), login: true)
                    } else {
                        library.enqueue(video)
                    }
                },
                remove: { [weak self] in
                    self?.clearSwipe()
                    self?.library.requestRemoval([video.id])
                })
            let host = NSHostingView(rootView: panel)
            host.sizingOptions = []
            host.frame = CGRect(x: 0, y: 0, width: width, height: cover.height)
            view = NSView()
            view.wantsLayer = true
            view.layer?.cornerRadius = 12
            view.layer?.masksToBounds = true
            view.clipsToBounds = true
            view.addSubview(host)
            canvas.addSubview(view, positioned: .above, relativeTo: nil)
            actions = view
        }
        let shown = width * min(1, fraction)
        view.frame = CGRect(x: cover.maxX - shown, y: cover.minY, width: shown, height: cover.height)
    }
}

private struct GridFooter: View {
    let library: Library?
    var body: some View {
        if let library {
            if let error = library.error {
                HStack {
                    Text(error).foregroundStyle(.secondary)
                    Button("重试", action: library.loadMore).pointerHighlight()
                }
            } else if library.loading {
                ProgressView().controlSize(.small)
            }
        }
    }
}

// Lay out both lines, author and footer off the scrolling thread. Render at
// backing resolution; a cover arrival must never trigger another text pass.
private struct GridCaption {
    let title: String
    let author: String
    let views: String
    let duration: String
    let info: SpaceVideoInfo?
    let showsUploader: Bool
    let reason: String?
    let followed: Bool
    let dark: Bool
    private static let date: DateFormatter = {
        let format = DateFormatter()
        format.locale = Locale(identifier: "zh_CN")
        format.dateFormat = "yyyy-MM-dd"
        return format
    }()
    let scale: CGFloat
    let width: CGFloat
    let ink: CGColor
    let secondary: CGColor
    let font: NSFont
    let authorFont: NSFont
    let counterFont: NSFont
    static let height: CGFloat = 110
    static let queue: OperationQueue = {
        let q = OperationQueue()
        q.name = "PiliPaw.GridText"
        q.qualityOfService = .userInitiated
        q.maxConcurrentOperationCount = 2
        return q
    }()

    func render() -> CGImage? {
        let height = Self.height
        guard
            let context = CGContext(
                data: nil, width: Int(width * scale), height: Int(height * scale),
                bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.scaleBy(x: scale, y: scale)
        func draw(
            _ text: String, font: NSFont, color: CGColor, y: CGFloat, maxWidth: CGFloat, right: Bool = false,
            double: Bool = false, leading: CGFloat = 2
        ) {
            guard !text.isEmpty, maxWidth > 0 else { return }
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font, .init(kCTForegroundColorAttributeName as String): color,
            ]
            let input = NSAttributedString(string: text, attributes: attrs)
            let typesetter = CTTypesetterCreateWithAttributedString(input)
            var index = 0
            for row in 0..<(double ? 2 : 1) {
                let n = CTTypesetterSuggestLineBreak(typesetter, index, Double(maxWidth))
                guard n > 0 else { return }
                let last = !double || row == 1
                let raw = CTTypesetterCreateLine(
                    typesetter, CFRange(location: index, length: last ? input.length - index : n))
                var line = raw
                if last && n + index < input.length {
                    let ellipsis = CTLineCreateWithAttributedString(
                        NSAttributedString(string: "…", attributes: attrs))
                    line = CTLineCreateTruncatedLine(raw, Double(maxWidth), .end, ellipsis) ?? raw
                }
                let x =
                    right ? width - (y > 65 ? 10 : 20) - CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
                          : (y > 65 ? 10 : leading)
                context.textPosition = CGPoint(x: x, y: y - CGFloat(row * 19))
                CTLineDraw(line, context)
                index += n
                if index >= input.length { break }
            }
        }
        let white = CGColor(gray: 1, alpha: 1)
        draw(title, font: font, color: ink, y: 44, maxWidth: width - 4, double: true)
        var end = width - 19
        if let info {
            let date = info.published.map { Self.date.string(from: Date(timeIntervalSince1970: Double($0))) }
                ?? info.publishedText
            let comments = info.comments.map { countText($0) + " 评论" }
            let details = [date, comments].compactMap { $0 }.joined(separator: "  ·  ")
            let reserved = (showsUploader ? 68 : 0) + (followed ? 43 : 0) + (reason == nil ? 0 : 42)
            let right = width - 29 - CGFloat(reserved)
            // Keep publication and counters when tags occupy a narrow card.
            let shortDate = info.published == nil ? nil : date.map { String($0.suffix(5)) }
            var coverComments = comments
            for detail in [details, date, shortDate].compactMap({ $0 }) where !detail.isEmpty {
                let w = ceil((detail as NSString).size(withAttributes: [.font: authorFont]).width)
                if w <= right {
                    draw(detail, font: authorFont, color: secondary, y: 4, maxWidth: w, right: true)
                    end = width - 29 - w
                    if detail == details { coverComments = nil }
                    break
                }
            }
            let plays = info.views.map { "▷ " + countText($0) }
            let bullets = info.danmaku.map { countText($0) + " 弹幕" }
            let counts = [plays, bullets, coverComments].compactMap { $0 }.joined(separator: "   ")
            let timeWidth = (duration as NSString).size(withAttributes: [.font: counterFont]).width
            draw(counts, font: counterFont, color: white, y: 75, maxWidth: width - 28 - ceil(timeWidth))
        } else {
            draw(views, font: counterFont, color: white, y: 75, maxWidth: width - 98)
        }
        let leading = drawLabels(in: context, end: end)
        draw(author, font: authorFont, color: secondary, y: 4, maxWidth: end - leading, leading: leading)
        draw(duration, font: counterFont, color: white, y: 75, maxWidth: 86, right: true)
        return context.makeImage()
    }

    private func drawLabels(in ctx: CGContext, end: CGFloat) -> CGFloat {
        var x: CGFloat = 2
        let available = end - (showsUploader ? UploaderBadge.size.width + 4 + 42 : 0)
        // Leave space for the follow label, the UP mark, the nickname and the bookmark.
        func pill(_ text: String, follow: Bool, limit: CGFloat) {
            guard limit >= 30 else { return }
            let color = VideoHint.color(follow: follow, dark: dark)
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 10, weight: .medium), .foregroundColor: color,
            ]
            func line(_ value: String) -> CTLine {
                CTLineCreateWithAttributedString(NSAttributedString(string: value, attributes: attributes))
            }
            let full = line(text)
            let label = CTLineCreateTruncatedLine(full, Double(limit - 8), .end, line("…")) ?? full
            let box = CTLineGetBoundsWithOptions(label, .useGlyphPathBounds)
            let rect = CGRect(x: x, y: 1, width: ceil(box.width) + 8, height: 15)
            ctx.setFillColor(color.copy(alpha: dark ? 0.16 : 0.11)!)
            ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 4, cornerHeight: 4, transform: nil))
            ctx.fillPath()
            ctx.textPosition = CGPoint(x: rect.midX - box.midX, y: rect.midY - box.midY)
            CTLineDraw(label, ctx)
            x = rect.maxX + 4
        }
        if let reason { pill(reason, follow: false, limit: available - x - (followed ? 43 : 0)) }
        if followed { pill("已关注", follow: true, limit: available - x) }
        if showsUploader {
            ctx.saveGState()
            ctx.translateBy(x: x, y: 15.5)
            ctx.scaleBy(x: 1, y: -1)
            UploaderBadge.draw(in: ctx, color: secondary, outlined: true)
            ctx.restoreGState()
            x += UploaderBadge.size.width + 4
        }
        return x
    }
}

private final class GridButton: NSButton {
    override var isFlipped: Bool { true }
    private let library: Library
    private weak var grid: VideoScrollView?
    private(set) var pendingCover: CGImage?
    private let cover = CALayer()
    private let shade = CAGradientLayer()
    private let progress = CALayer()
    private let label = CALayer()
    private let mark = CALayer()
    private var badge: CATextLayer?
    private let select = CALayer()
    private let fallback = CALayer()
    private var imageRequest: Task<Void, Never>?
    private var render: Operation?
    private var key = ""
    private var item: Video?
    private var followed = false
    private static let blue = NSColor(Color.bili).cgColor
    private static let headline = NSFont.systemFont(ofSize: 14, weight: .semibold)
    private static let caption = NSFont.systemFont(ofSize: 12)
    private static let number = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
    private static func symbol(_ name: String, tint: NSColor) -> CGImage? {
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(paletteColors: [tint]))
        return image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }
    private static let bookmark = symbol("bookmark.fill", tint: NSColor(Color.bili))
    private static let check = symbol("checkmark", tint: .white)
    private static let photo = symbol("photo", tint: .gray)
    init(library: Library, grid: VideoScrollView) {
        self.library = library
        self.grid = grid
        super.init(frame: .zero)
        title = ""
        isBordered = false
        isTransparent = true
        setButtonType(.momentaryPushIn)
        target = self
        action = #selector(open)
        let host = CALayer()
        layer = host
        wantsLayer = true
        cover.cornerRadius = 12
        cover.masksToBounds = true
        cover.contentsGravity = .resizeAspectFill
        cover.backgroundColor = CGColor(gray: 0.5, alpha: 0.13)
        shade.colors = [CGColor(gray: 0, alpha: 0), CGColor(gray: 0, alpha: 0.70)]
        progress.backgroundColor = Self.blue
        cover.addSublayer(shade)
        cover.addSublayer(progress)
        mark.contents = Self.bookmark
        mark.contentsGravity = .resizeAspect
        fallback.contents = Self.photo
        fallback.contentsGravity = .resizeAspect
        select.cornerRadius = 11
        select.borderColor = CGColor(gray: 1, alpha: 1)
        select.borderWidth = 2
        select.contentsGravity = .resizeAspect
        for sub in [cover, fallback, label, mark, select] { host.addSublayer(sub) }
    }
    required init?(coder: NSCoder) { fatalError() }
    var thumbnailFrame: CGRect { cover.frame.offsetBy(dx: frame.minX, dy: frame.minY) }
    @objc private func open() {
        guard let item else { return }
        if grid?.dismissGridOverlay() == true { return }
        grid?.clearCursor()
        if grid?.selecting == true {
            if !library.selection.insert(item.id).inserted { library.selection.remove(item.id) }
        } else {
            library.open(item)
        }
    }
    override func menu(for event: NSEvent) -> NSMenu? {
        guard let item else { return nil }
        return NSHostingMenu(
            rootView: GridCardActions(
                video: item, library: library, bookmarked: library.bookmarked(item),
                inWatchLater: grid?.watchLater == true))
    }
    func recycle() {
        imageRequest?.cancel()
        pendingCover = nil
        imageRequest = nil
        render?.cancel()
        render = nil
        key = ""
        item = nil
        isHidden = true
        cover.contents = nil
        label.contents = nil
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        drawCaption()
    }
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        drawCaption()
    }
    private func drawCaption() {
        guard let video = item, bounds.width > 0 else { return }
        render?.cancel()
        let spec = effectiveAppearance.performAsCurrentDrawingAppearanceResult {
            GridCaption(
                title: video.title.replacingOccurrences(of: "\n", with: " "), author: video.author,
                views: video.views > 0 ? (video.live ? "◉ " : "▷ ") + countText(video.views) : "",
                duration: video.live ? "直播中" : video.duration > 0 ? clockText(Double(video.duration)) : "",
                info: grid?.isSpace == true ? video.spaceInfo : nil,
                showsUploader: video.showsUploader, reason: video.recommendationReason, followed: followed,
                dark: effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua,
                scale: window?.backingScaleFactor ?? 2, width: bounds.width,
                ink: NSColor.labelColor.cgColor, secondary: NSColor.secondaryLabelColor.cgColor,
                font: Self.headline, authorFont: Self.caption, counterFont: Self.number)
        }
        let op = BlockOperation()
        op.addExecutionBlock { [weak self, weak op] in
            guard let op, !op.isCancelled else { return }
            let image = spec.render()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.render === op, !op.isCancelled else { return }
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                self.label.contents = image
                CATransaction.commit()
            }
        }
        render = op
        GridCaption.queue.addOperation(op)
    }
    private func showBadge(_ text: String?) {
        guard let text, !text.isEmpty else { badge?.isHidden = true; return }
        let tag = badge ?? CATextLayer()
        if badge == nil {
            tag.fontSize = 11
            tag.foregroundColor = CGColor(gray: 1, alpha: 1)
            tag.alignmentMode = .center
            tag.truncationMode = .end
            tag.cornerRadius = 5
            tag.contentsScale = window?.backingScaleFactor ?? 2
            cover.addSublayer(tag)
            badge = tag
        }
        tag.backgroundColor = Self.blue
        tag.string = text
        tag.frame = CGRect(x: 8, y: 8, width: min(bounds.width - 16, CGFloat(text.count) * 12 + 14), height: 17)
        tag.isHidden = false
    }
    func refreshFollow(_ ids: Set<Int>, from source: CreatorFollows) {
        guard let item, let mid = item.mid, ids.contains(mid) else { return }
        let current = source.isFollowing(item)
        guard current != followed else { return }
        followed = current
        describe(item)
        drawCaption()
    }
    private func describe(_ video: Video) {
        let labels = [video.recommendationReason ?? "", followed ? "已关注" : ""]
        let author = video.showsUploader ? "UP主 " + video.author : video.author
        setAccessibilityLabel(([video.title] + labels + [author]).filter { !$0.isEmpty }.joined(separator: "，"))
    }
    func apply(_ video: Video, frame rect: CGRect, resolution: Int, followed: Bool) {
        let changed = item != video || self.followed != followed
        let request = "\(video.cover)@\(resolution)"
        let bookmarked = library.bookmarked(video)
        let selecting = grid?.selecting == true
        if !changed, frame == rect, key == request, !selecting, select.isHidden, mark.isHidden == !bookmarked {
            return
        }
        let resized = frame.size != rect.size
        if frame != rect { frame = rect }
        if isHidden { isHidden = false }
        let w = rect.width
        let h = rect.height - 65
        if changed {
            item = video
            self.followed = followed
            describe(video)
        }
        if changed || resized {
            cover.frame = CGRect(x: 0, y: 0, width: w, height: h)
            shade.frame = CGRect(x: 0, y: h - 45, width: w, height: 45)
            fallback.frame = CGRect(x: w / 2 - 14, y: h / 2 - 14, width: 28, height: 28)
            mark.frame = CGRect(x: w - 16, y: h + 49, width: 14, height: 16)
            select.frame = CGRect(x: 9, y: 9, width: 22, height: 22)
            label.frame = CGRect(x: 0, y: h - 45, width: w, height: GridCaption.height)
            let portion = video.duration > 0 ? min(1, max(0, video.resume / Double(video.duration))) : 0
            progress.frame = CGRect(x: 0, y: h - 3, width: w * portion, height: 3)
            if grid?.isSpace == true { showBadge(video.spaceInfo?.badge) }
            drawCaption()
        }
        mark.isHidden = !bookmarked
        select.isHidden = !selecting
        let selected = selecting && library.selection.contains(video.id)
        if selecting {
            select.contents = selected ? Self.check : nil
            select.backgroundColor = selected ? Self.blue : CGColor(gray: 0, alpha: 0.4)
        }
        setAccessibilitySelected(selected)
        guard key != request else { return }
        key = request
        pendingCover = nil
        imageRequest?.cancel()
        imageRequest = nil
        fallback.isHidden = !video.cover.isEmpty
        cover.contents = nil
        guard !video.cover.isEmpty else { return }
        if let existing = ImageStore.shared.cachedBitmap(request) {
            show(existing)
            return
        }
        imageRequest = Task { [weak self] in
            do {
                let value = try await ImageStore.shared.loadBitmap(video.cover, width: resolution)
                guard let self, !Task.isCancelled, key == request else { return }
                pendingCover = value
                grid?.scheduleCovers()
            } catch {
                if !Task.isCancelled, self?.key == request { self?.fallback.isHidden = false }
            }
        }
    }
    func publishCover() {
        if let pendingCover { show(pendingCover) }
        pendingCover = nil
    }
    private func show(_ image: CGImage) {
        #if SCROLL_CHECK
            let start = CACurrentMediaTime()
            defer { ScrollTrace.event("publish", start) }
        #endif
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cover.contents = image
        CATransaction.commit()
    }
}

extension NSAppearance {
    fileprivate func performAsCurrentDrawingAppearanceResult<T>(_ block: () -> T) -> T {
        var result: T!
        performAsCurrentDrawingAppearance { result = block() }
        return result
    }
}
