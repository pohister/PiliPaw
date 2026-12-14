import SwiftUI

// Static layouts can be cached with their segment. Animated runs belong
// to the visible button and are cancelled when its cell is recycled.
@MainActor final class TimelineCaption {
    let text: String
    let runs: CommentRuns
    private var measured = CGSize.zero
    private var lastWidth: CGFloat = -1

    init(_ segment: PostSegment, button: NSButton? = nil) {
        text = segment.captionLine?.content ?? segment.text
        runs = CommentRuns(segment.captionLine?.inlinePieces ?? [.text(segment.text)], duration: 0, button: button)
    }

    func measure(_ width: CGFloat) -> CGSize {
        if width != lastWidth {
            lastWidth = width
            measured = runs.fittingSize(width)
        }
        return measured
    }
}

struct TimelineCard: NSViewRepresentable {
    let library: Library
    let post: Post
    let busy: Bool
    let interactions: Bool
    let repost: () -> Void
    let openTopic: (SocialTarget) -> Void
    @Environment(\.openURL) private var open
    @Environment(\.isEnabled) private var enabled

    // Keep the complete SwiftUI layout for interactive attachments, original
    // posts, async title lookups and the author's management controls.
    static func supports(_ row: Post, owner: Int?, disputes: Bool) -> Bool {
        row.original == nil && row.mid != owner && row.tribe == nil && row.voteID == 0 && row.reserve.isEmpty
            && !row.pinned && !row.isPrivate && row.segment.accessCard == nil && row.attachment == nil
            && row.audio == nil && row.videoCard == nil && (!disputes || row.metadata.dispute.isEmpty)
            && row.segment.captionLine?.needsTitleLookup != true
            && !row.metadata.interactions.contains { !$0.pictures.isEmpty || $0.captionLine?.needsTitleLookup == true
                || $0.captionLine?.runs.contains { $0.link?.scheme == "piliplus-vote" } == true }
    }

    private func activate(_ url: URL) {
        guard let line = post.segment.captionLine else { return }
        if !PostLineView.follow(url, on: line, library: library, openTopic: openTopic, open: open) {
            NSWorkspace.shared.open(url)
        }
    }

    func makeNSView(context: Context) -> Container { Container() }
    func updateNSView(_ view: Container, context: Context) { view.bind(self) }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView view: Container, context: Context) -> CGSize? {
        guard let w = proposal.width, w.isFinite, w > 0 else { return nil }
        return .init(width: w, height: view.cell.height(w))
    }
    static func dismantleNSView(_ view: Container, coordinator: ()) { view.recycle() }

    final class Container: NSView {
        private static var spares = [Cell]()
        let cell = spares.popLast() ?? Cell()
        override init(frame: NSRect) {
            super.init(frame: frame)
            addSubview(cell)
        }
        required init?(coder: NSCoder) { fatalError() }
        override func hitTest(_ point: NSPoint) -> NSView? {
            // Return the gaps between controls to the post's background.
            let hit = super.hitTest(point)
            return hit is NSButton || hit is TimelineAlbum.Album ? hit : nil
        }
        func bind(_ next: TimelineCard) {
            #if SCROLL_CHECK
                let start = CACurrentMediaTime()
                defer { ScrollTrace.event("createPost", start) }
            #endif
            cell.bind(next)
        }
        override func layout() {
            super.layout()
            cell.frame = bounds
        }
        func recycle() {
            cell.removeFromSuperview()
            cell.reset()
            if Self.spares.count < 6 { Self.spares.append(cell) }
        }
    }

    final class Caption: ReplyButton {
        var text: TimelineCaption?
        var link: ((URL) -> Void)?
        override var isFlipped: Bool { true }
        override func draw(_ dirtyRect: NSRect) { text?.runs.draw() }
        override func mouseUp(with event: NSEvent) {
            let point = convert(event.locationInWindow, from: nil)
            if isEnabled, bounds.contains(point), let url = text?.runs.link(at: point) {
                alphaValue = 1
                link?(url)
            } else {
                super.mouseUp(with: event)
            }
        }
    }

    final class Highlight: NSView {
        private let author = ReplyButton()
        private let body = PlainComment.TextButton()
        private var authorWidth: CGFloat = 0
        private var mid = 0
        weak var card: Cell?
        override var isFlipped: Bool { true }
        override init(frame: NSRect) {
            super.init(frame: frame)
            for button in [author, body] {
                button.isBordered = false
                button.title = ""
                button.target = self
                button.action = #selector(selected(_:))
                addSubview(button)
            }
            author.lineBreakMode = .byTruncatingTail
            body.label.font = .preferredFont(forTextStyle: .callout)
            body.label.textColor = .secondaryLabelColor
            body.label.maximumNumberOfLines = 3
        }
        required init?(coder: NSCoder) { fatalError() }
        func apply(_ row: PostInteraction, library: Library) {
            mid = row.mid
            author.isHidden = row.author.isEmpty
            author.isEnabled = row.mid > 0
            author.attributedTitle = NSAttributedString(
                string: row.author + "：",
                attributes: [
                    .foregroundColor: row.vip ? NSColor.systemRed : .labelColor,
                    .font: NSFont.systemFont(
                        ofSize: NSFont.preferredFont(forTextStyle: .callout).pointSize, weight: .medium),
                ])
            authorWidth = row.author.isEmpty ? 0 : ceil(author.attributedTitle.size().width) + 2
            body.label.stringValue = row.text
            body.label.isHidden = row.captionLine != nil
            if let line = row.captionLine {
                body.runs = CommentRuns(line.inlinePieces, duration: 0, button: body, library: library,
                                        font: body.label.font, color: .secondaryLabelColor)
            } else {
                body.runs = nil
                body.setAccessibilityCustomActions([])
            }
            body.needsDisplay = true
            body.setAccessibilityLabel(row.text)
        }
        @objc private func selected(_ sender: NSButton) {
            guard let row = card?.row, row.enabled else { return }
            row.library.show(sender === author ? .author(mid) : .dynamicDetail(row.post.id))
        }
        func size(_ width: CGFloat) -> CGSize {
            let width = max(1, width)
            let x = min(authorWidth, width * 0.48)
            let w = width - x
            if let runs = body.runs {
                return CGSize(width: width, height: max(16, runs.measure(w, limit: 3).height))
            }
            let bounds = NSRect(x: 0, y: 0, width: w, height: 10000)
            let size = body.label.cell?.cellSize(forBounds: bounds) ?? .zero
            return CGSize(width: min(width, x + ceil(size.width)), height: max(16, ceil(size.height)))
        }
        override func layout() {
            super.layout()
            let x = min(authorWidth, bounds.width * 0.48)
            let offset = (body.runs?.firstBaseline ?? 0) - author.firstBaselineOffsetFromTop
            author.frame = .init(x: 0, y: max(0, round(offset)), width: x, height: 16)
            body.frame = .init(x: x, y: 0, width: max(0, bounds.width - x), height: bounds.height)
        }
    }

    final class Cell: NSView {
        private let author = CommentHeader(inline: true)
        private let topic = ReplyButton()
        private var topicWidth: CGFloat = 0
        private var highlights = [Highlight]()
        private let stripe = NSBox()
        private let caption = Caption()
        private let album = TimelineAlbum.Album()
        private let like = ReplyActions.Item()
        private let forward = ReplyActions.Item()
        private let reply = ReplyActions.Item()
        private let separator = NSBox()
        fileprivate var row: TimelineCard?
        override var isFlipped: Bool { true }
        override init(frame: NSRect) {
            super.init(frame: frame)
            for button in [caption, topic, like, forward, reply] as [ReplyButton] {
                button.title = ""
                button.target = self
                button.action = #selector(press(_:))
                button.isBordered = false
                addSubview(button)
            }
            stripe.boxType = .custom
            stripe.borderWidth = 0
            stripe.fillColor = .quaternaryLabelColor
            stripe.cornerRadius = 1
            addSubview(stripe)
            separator.boxType = .separator
            addSubview(author)
            addSubview(album)
            addSubview(separator)
        }
        required init?(coder: NSCoder) { fatalError() }

        @objc private func press(_ button: NSButton) {
            guard let row else { return }
            let post = row.post
            if button === like {
                row.library.vote(.post(post.id), current: post.liked ? 1 : 0)
            } else if button === forward {
                row.repost()
            } else if button === topic, let tag = post.topic {
                row.openTopic(tag)
            } else {
                row.library.show(.dynamicDetail(post.id, comments: button === reply))
            }
        }

        func reset() {
            author.reset()
            row = nil
            caption.link = nil
            caption.text = nil
            caption.setAccessibilityCustomActions([])
            for highlight in highlights { highlight.removeFromSuperview() }
            highlights.removeAll()
            album.reset()
            for button in [like, forward, reply] {
                button.layer?.borderWidth = 0
                button.layer?.backgroundColor = nil
            }
        }

        func bind(_ next: TimelineCard) {
            let post = next.post
            if row?.post.segment !== post.segment {
                topic.isHidden = post.topic == nil
                if let tag = post.topic {
                    topic.attributedTitle = NSAttributedString(
                        string: "#" + tag.name + "#",
                        attributes: [
                            .font: NSFont.preferredFont(forTextStyle: .body), .foregroundColor: NSColor.systemBlue,
                        ])
                    topic.lineBreakMode = .byTruncatingTail
                    topicWidth = ceil(topic.attributedTitle.size().width) + 4
                }
                caption.text = post.segment.captionLine?.hasEmoji == true
                    ? TimelineCaption(post.segment, button: caption) : post.segment.feedCaption
                caption.isHidden = caption.text?.text.isEmpty != false
                caption.needsDisplay = true
                caption.setAccessibilityLabel(caption.text?.text)
                caption.setAccessibilityHelp("查看动态详情")
                let actions = (post.segment.captionLine?.runs ?? []).compactMap { run -> NSAccessibilityCustomAction? in
                    guard let link = run.link else { return nil }
                    return NSAccessibilityCustomAction(name: run.value) { [weak self] in
                        guard let row = self?.row, row.enabled else { return false }
                        row.activate(link)
                        return true
                    }
                }
                caption.setAccessibilityCustomActions(actions)
                album.isHidden = post.segment.pictures.isEmpty
                let sources = post.segment.pictures
                let widths = post.segment.pictureWidths
                TimelineAlbum(sources: sources, dimensions: post.segment.dimensions, openDetail: { [weak self] in
                    guard let row = self?.row else { return }
                    row.library.show(.dynamicDetail(row.post.id))
                }) { PhotoGallery.open(sources, at: $0, widths: widths) }.bind(album)
            }
            if row?.post.segment !== post.segment || row?.interactions != next.interactions {
                let rows = next.interactions ? post.metadata.interactions : []
                while highlights.count > rows.count { highlights.removeLast().removeFromSuperview() }
                for (i, message) in rows.enumerated() {
                    if i == highlights.count {
                        let view = Highlight()
                        addSubview(view)
                        highlights.append(view)
                        view.card = self
                    }
                    highlights[i].apply(message, library: next.library)
                }
                stripe.isHidden = highlights.isEmpty
            }
            if row?.post.segment !== post.segment || row?.enabled != next.enabled {
                author.bind(post.segment.author, library: next.library, enabled: next.enabled)
            }
            row = next
            album.enabled = next.enabled
            topic.isEnabled = next.enabled
            caption.link = next.activate
            caption.isEnabled = next.enabled
            func button(
                _ item: NSButton, _ name: String, _ symbol: String, _ count: Int, color: NSColor = .secondaryLabelColor
            ) {
                item.isEnabled = next.enabled && !next.busy
                item.image = DynamicView.counter(symbol, count)
                item.imagePosition = .imageOnly
                item.imageScaling = .scaleNone
                item.contentTintColor = color
                item.setAccessibilityLabel(name)
                item.setAccessibilityValue(String(count))
                item.toolTip = "\(name) · \(count)"
            }
            button(
                like, post.liked ? "取消赞" : "赞", post.liked ? "hand.thumbsup.fill" : "hand.thumbsup",
                post.likeCount, color: post.liked ? .systemRed : .labelColor)
            button(forward, "转发", "arrowshape.turn.up.right", post.forwardCount)
            button(reply, "评论", "bubble.left", post.commentCount)
            reply.isHidden = post.commentType <= 0 || post.commentID <= 0
            needsLayout = true
        }

        func height(_ width: CGFloat) -> CGFloat {
            let captionHeight = caption.isHidden ? 0 : (caption.text?.measure(width).height ?? 0) + 9
            let extra = highlights.reduce(CGFloat(0)) { $0 + $1.size(width - 10).height + 5 }
            return CommentHeader.postDiameter + captionHeight + (album.isHidden ? 0 : album.height(width) + 9)
                + (highlights.isEmpty ? 0 : 4 + extra) + 9 + 28 + 13
        }
        override func layout() {
            super.layout()
            let width = bounds.width
            guard width > 0 else { return }
            let tagWidth = topic.isHidden ? 0 : min(topicWidth, width * 0.42)
            let available = width - tagWidth
            topic.frame = .init(x: available, y: CommentHeader.postDiameter / 2 - 11, width: tagWidth, height: 22)
            author.frame = .init(x: 0, y: 0, width: max(0, available - (tagWidth > 0 ? 8 : 0)), height: CommentHeader.postDiameter)
            var y = author.frame.maxY
            if !caption.isHidden, let size = caption.text?.measure(width) {
                caption.frame = .init(origin: .init(x: 0, y: y + 9), size: size)
                y = caption.frame.maxY
            }
            if !album.isHidden {
                album.frame = .init(x: 0, y: y + 9, width: width, height: album.height(width))
                y = album.frame.maxY
            }
            if !highlights.isEmpty {
                let top = y + 9
                y = top
                for item in highlights {
                    let size = item.size(width - 10)
                    item.frame = .init(x: 10, y: y, width: max(0, width - 10), height: size.height)
                    y += size.height + 5
                }
                y -= 5
                stripe.frame = .init(x: 0, y: top, width: 2, height: y - top)
            }
            var left: CGFloat = 0
            for item in [like, forward, reply] where !item.isHidden {
                let w = item.image?.size.width ?? 30
                item.frame = .init(x: left, y: y + 9, width: w, height: 28)
                left += w + 16
            }
            separator.frame = .init(x: 0, y: y + 49, width: width, height: 1)
        }
    }
}
