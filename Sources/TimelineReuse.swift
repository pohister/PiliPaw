import SwiftUI

// The same segment can appear in a resized feed and a detail window. Only
// the feed uses this TextKit layout. The detail still has selectable text.
@MainActor final class TimelineCaption {
    private let storage = NSTextStorage()
    private let layout = NSLayoutManager()
    private let container = NSTextContainer()
    private var measured = CGSize.zero
    private static let link = NSAttributedString.Key("PiliPlus.post.link")
    var text: String { storage.string }

    init(_ segment: PostSegment) {
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        let font = NSFont.preferredFont(forTextStyle: .body)
        var linked = false
        for run in segment.captionLine?.runs ?? [ArticleRun(value: segment.text)] {
            if linked && run.link != nil { storage.append(NSAttributedString(string: "\u{2002}")) }
            linked = run.link != nil
            var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.labelColor]
            if let url = run.link {
                attributes[Self.link] = url
                attributes[.foregroundColor] = NSColor.systemBlue
            }
            storage.append(NSAttributedString(string: run.value, attributes: attributes))
        }
    }
    func measure(_ width: CGFloat) -> CGSize {
        if width != container.size.width {
            container.size = CGSize(width: width, height: .greatestFiniteMagnitude)
            layout.ensureLayout(for: container)
            let used = layout.usedRect(for: container)
            measured = .init(width: min(width, ceil(used.width)), height: ceil(used.height))
        }
        return measured
    }
    func draw() { layout.drawGlyphs(forGlyphRange: layout.glyphRange(for: container), at: .zero) }
    func url(at point: NSPoint) -> URL? {
        let i = layout.glyphIndex(for: point, in: container)
        guard NSLocationInRange(i, layout.glyphRange(for: container)),
            layout.boundingRect(forGlyphRange: NSRange(location: i, length: 1), in: container).contains(point)
        else { return nil }
        return storage.attribute(Self.link, at: layout.characterIndexForGlyph(at: i), effectiveRange: nil) as? URL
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
            && !(row.segment.captionLine?.runs.contains { $0.needsVideoTitle || $0.link?.host == "b23.tv" } ?? false)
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
        override func draw(_ dirtyRect: NSRect) { text?.draw() }
        override func mouseUp(with event: NSEvent) {
            let point = convert(event.locationInWindow, from: nil)
            if isEnabled, bounds.contains(point), let url = text?.url(at: point) {
                alphaValue = 1
                link?(url)
            } else {
                super.mouseUp(with: event)
            }
        }
    }

    final class Author: ReplyButton {
        var avatar: NSImage? { didSet { needsDisplay = true } }
        var verification, level: NSImage?
        var name = NSAttributedString()
        var width: CGFloat { 40 + ceil(name.size().width) + (level.map { $0.size.width + 6 } ?? 0) }

        override func draw(_ dirtyRect: NSRect) {
            NSGraphicsContext.saveGraphicsState()
            let rect = CGRect(x: 0, y: 0, width: 32, height: 32)
            NSBezierPath(ovalIn: rect).addClip()
            NSColor.quaternaryLabelColor.setFill()
            rect.fill()
            avatar?.draw(in: rect)
            NSGraphicsContext.restoreGraphicsState()
            verification?.draw(in: .init(x: 18, y: 0, width: 14, height: 14))
            name.draw(at: NSPoint(x: 40, y: round((32 - name.size().height) / 2)))
            if let level {
                level.draw(
                    at: .init(x: 46 + ceil(name.size().width), y: round((32 - level.size.height) / 2)),
                    from: .zero, operation: .sourceOver, fraction: 1)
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
            body.label.isHidden = row.mentionLine != nil
            if let line = row.mentionLine {
                let pieces = line.runs.map { run -> Comment.Piece in
                    guard let url = run.link else { return .text(run.value) }
                    return .link(.init(label: run.value, url: url, topicID: run.postTopic?.id))
                }
                body.runs = CommentRuns(pieces, duration: 0, button: body, library: library,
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
            author.frame = .init(x: 0, y: 0, width: x, height: 16)
            body.frame = .init(x: x, y: 0, width: max(0, bounds.width - x), height: bounds.height)
        }
    }

    final class Cell: NSView {
        private let author = Author()
        private let date = NSTextField(labelWithString: "")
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
        private var avatarTask: Task<Void, Never>?
        fileprivate var row: TimelineCard?
        override var isFlipped: Bool { true }
        override init(frame: NSRect) {
            super.init(frame: frame)
            for button in [author, caption, topic, like, forward, reply] as [ReplyButton] {
                button.title = ""
                button.target = self
                button.action = #selector(press(_:))
                button.isBordered = false
                addSubview(button)
            }
            date.textColor = .secondaryLabelColor
            date.lineBreakMode = .byTruncatingTail
            stripe.boxType = .custom
            stripe.borderWidth = 0
            stripe.fillColor = .quaternaryLabelColor
            stripe.cornerRadius = 1
            addSubview(stripe)
            separator.boxType = .separator
            addSubview(date)
            addSubview(album)
            addSubview(separator)
        }
        required init?(coder: NSCoder) { fatalError() }

        @objc private func press(_ button: NSButton) {
            guard let row else { return }
            let post = row.post
            if button === author {
                row.library.show(.author(post.mid))
            } else if button === like {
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
            avatarTask?.cancel()
            avatarTask = nil
            row = nil
            caption.link = nil
            caption.text = nil
            caption.setAccessibilityCustomActions([])
            album.reset()
            author.avatar = nil
            for button in [like, forward, reply] {
                button.layer?.borderWidth = 0
                button.layer?.backgroundColor = nil
            }
        }

        func bind(_ next: TimelineCard) {
            let post = next.post
            if row?.post.segment !== post.segment {
                avatarTask?.cancel()
                author.name = NSAttributedString(
                    string: post.name,
                    attributes: [
                        .font: NSFont.preferredFont(forTextStyle: .headline),
                        .foregroundColor: post.vip ? NSColor.systemRed : NSColor.labelColor,
                    ])
                author.verification = post.badges.avatar.map(BadgeArt.avatar)
                author.level = post.badges.level.map(BadgeArt.level)
                author.setAccessibilityLabel(
                    post.name + (post.badges.avatar.map { "，" + $0.rawValue } ?? "")
                        + (post.badges.level.map { "，等级 \($0.value)" } ?? ""))
                author.setAccessibilityHelp("打开个人空间")
                author.avatar = nil
                if let image = ImageStore.shared.cachedBitmap(post.avatar + "@96") {
                    author.avatar = NSImage(cgImage: image, size: .init(width: 32, height: 32))
                } else if !post.avatar.isEmpty {
                    let url = post.avatar
                    avatarTask = Task { [weak author] in
                        do {
                            let image = try await ImageStore.shared.load(url, width: 96)
                            if !Task.isCancelled { author?.avatar = image }
                        } catch {
                            if !Task.isCancelled {
                                author?.avatar = NSImage(
                                    systemSymbolName: "person.circle", accessibilityDescription: "头像不可用")
                            }
                        }
                    }
                }
                date.stringValue = post.date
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
                caption.text = post.segment.feedCaption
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
                TimelineAlbum(sources: sources, openDetail: { [weak self] in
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
            row = next
            album.enabled = next.enabled
            topic.isEnabled = next.enabled
            caption.link = next.activate
            author.isEnabled = next.enabled && post.mid > 0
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
            return 32 + captionHeight + (album.isHidden ? 0 : album.height(width) + 9)
                + (highlights.isEmpty ? 0 : 4 + extra) + 9 + 28 + 13
        }
        override func layout() {
            super.layout()
            let width = bounds.width
            guard width > 0 else { return }
            let tagWidth = topic.isHidden ? 0 : min(topicWidth, width * 0.42)
            let available = width - tagWidth
            topic.frame = .init(x: available, y: 5, width: tagWidth, height: 22)
            author.frame = .init(x: 0, y: 0, width: min(available, author.width), height: 32)
            let x = author.frame.maxX + 7
            date.frame = .init(x: x, y: 7, width: max(0, available - x), height: 19)
            var y: CGFloat = 32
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
