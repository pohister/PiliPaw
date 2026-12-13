import SwiftUI

// Both the list and visible footers use the same two-line layout. Only
// visible buttons attach actions and load missing sticker images.
@MainActor final class PlainReplyPreview: NSView {
    private static let font = NSFont.systemFont(ofSize: 12)
    private static let nameFont = NSFont.systemFont(ofSize: 12, weight: .semibold)
    private static let badgeSpace = UploaderBadge.size.width + 4
    private static let colon: NSString = "："
    private static let colonWidth = ceil(colon.size(withAttributes: [.font: nameFont]).width)
    private static let accent = NSColor(Color.bili)
    private static let line = ceil(font.ascender - font.descender)
    private static let nameBaseline = NSLayoutManager().defaultBaselineOffset(for: nameFont)
    struct Metrics {
        var lines: [(name: CGFloat, top: CGFloat, height: CGFloat)] = []
        var height: CGFloat = 8 + 17 + 8
    }
    private var metrics = Metrics()
    private var highlightsToMeasure: [Comment]?
    private var measuredWidth: CGFloat?
    private var rows = [(name: Item, body: Item)]()
    private let thread = Item()
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        thread.isLink = true
        addSubview(thread)
        thread.addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow,
            .mouseEnteredAndExited], owner: thread))
    }
    required init?(coder: NSCoder) { fatalError() }

    func update(library: Library, entry: Comment, highlights: [Comment], title: String,
                player: Playback?, duration: Double, metrics: Metrics? = nil, open: @escaping (Comment) -> Void) {
        if let metrics {
            self.metrics = metrics
            highlightsToMeasure = nil
        } else if highlightsToMeasure != highlights {
            highlightsToMeasure = highlights
            measuredWidth = nil
        }
        while rows.count > highlights.count {
            let removed = rows.removeLast()
            removed.name.removeFromSuperview()
            removed.body.removeFromSuperview()
        }
        for (i, reply) in highlights.enumerated() {
            if i == rows.count {
                let name = Item(), body = Item()
                name.isName = true
                addSubview(body)
                addSubview(name)
                rows.append((name, body))
            }
            let row = rows[i]
            row.name.isEnabled = reply.authorID > 0
            row.name.bind(reply.author, font: Self.nameFont, color: reply.vip ? .systemRed : .linkColor,
                          uploader: reply.byline.uploader) {
                library.show(.author(reply.authorID))
            }
            row.body.bind(Self.message(reply), font: Self.font, color: .labelColor) { open(reply) }
            row.body.bindRuns(reply.pieces, library: library, player: player, duration: duration)
        }
        thread.bind(title + " ›", font: Self.font, color: Self.accent) { open(entry) }
        needsLayout = true
    }

    private static func message(_ reply: Comment) -> String {
        reply.text.isEmpty && !reply.pictures.isEmpty ? "[图片]" : reply.text
    }

    static func measure(_ width: CGFloat, highlights: [Comment]) -> Metrics {
        let usable = max(1, width - 18)
        var metrics = Metrics()
        for reply in highlights {
            let name = NSAttributedString(string: reply.author, attributes: [.font: nameFont])
            let nameWidth = min(ceil(name.size().width) + colonWidth + (reply.byline.uploader ? badgeSpace : 0),
                                floor(usable * 0.5))
            let indent = nameWidth + 3
            let top, height: CGFloat
            if reply.pieces.isEmpty {
                // Plain previews need at most two lines, so it is enough to
                // check if the body fits beside the name on the first line.
                let label = NSAttributedString(string: message(reply), attributes: [.font: font])
                let rect = label.boundingRect(with: CGSize(width: max(1, usable - indent), height: 2 * line),
                    options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], context: nil)
                top = 0
                height = rect.height > line ? 2 * line : line
            } else {
                let runs = CommentRuns(reply.pieces, duration: 0, button: nil, font: font)
                let result = runs.measure(usable, limit: 2, firstLineIndent: indent)
                top = max(0, runs.firstBaseline - nameBaseline)
                height = max(top + line, result.height)
            }
            metrics.lines.append((nameWidth, top, height))
            metrics.height += height + 7
        }
        return metrics
    }

    // The player already provides the row metrics. In detail windows SwiftUI
    // proposes the width independently, so cache the result for layout.
    func height(for width: CGFloat) -> CGFloat {
        if let highlightsToMeasure, measuredWidth != width {
            metrics = Self.measure(width, highlights: highlightsToMeasure)
            measuredWidth = width
        }
        return metrics.height
    }

    override func layout() {
        super.layout()
        _ = height(for: bounds.width)
        let usable = max(1, bounds.width - 18)
        var y: CGFloat = 8
        for (row, line) in zip(rows, metrics.lines) {
            let (name, top, height) = line
            let leading = height == Self.line && !row.body.hasRuns ? name + 3 : 0
            row.body.fitRuns(usable, indent: name + 3 - leading)
            row.name.frame = NSRect(x: 9, y: y + top, width: name, height: Self.line)
            row.body.frame = NSRect(x: 9 + leading, y: y, width: max(1, usable - leading), height: height)
            y += height + 7
        }
        thread.frame = NSRect(x: 5, y: y, width: min(usable + 8, thread.linkWidth), height: 17)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.labelColor.withAlphaComponent(0.05).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).fill()
    }

    private final class Item: ReplyButton {
        private var label = NSMutableAttributedString()
        private var indent: CGFloat = 0
        private var textColor: NSColor?
        private var uploader = false
        var isName = false
        var isLink = false
        var linkWidth: CGFloat { ceil(label.size().width) + 8 }
        private var activate: (() -> Void)?
        private var pieces = [Comment.Piece]()
        private var runs: CommentRuns?
        private var duration: Double = 0
        private var aid: Int?
        private weak var player: Playback?
        private var hovered = false { didSet { needsDisplay = true } }
        override var isFlipped: Bool { true }

        func bind(_ text: String, font: NSFont, color: NSColor, uploader: Bool = false, action: @escaping () -> Void) {
            isBordered = false
            target = self
            self.action = #selector(trigger)
            activate = action
            guard label.string != text || textColor != color || self.uploader != uploader else { return }
            self.uploader = uploader
            textColor = color
            setAccessibilityLabel(uploader ? text + "，UP 主" : text)
            label = NSMutableAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
            indent = 0
            needsDisplay = true
        }
        var hasRuns: Bool { runs != nil }
        func bindRuns(_ pieces: [Comment.Piece], library: Library, player: Playback?, duration: Double) {
            if pieces.isEmpty && self.pieces.isEmpty { return }
            guard pieces != self.pieces || self.duration != duration || self.player !== player || aid != player?.aid else { return }
            self.pieces = pieces
            self.duration = duration
            self.player = player
            aid = player?.aid
            needsDisplay = true
            if pieces.isEmpty {
                runs = nil
                setAccessibilityCustomActions([])
            } else {
                runs = CommentRuns(pieces, duration: duration, button: self, library: library, font: PlainReplyPreview.font) { [weak self] in
                    self?.seek($0)
                }
            }
        }
        private func seek(_ seconds: Int) {
            guard let player, player.ready, !player.video.live, player.window != nil, player.aid == aid,
                  Double(seconds) <= player.clock.duration else { return }
            player.seek(Double(seconds))
        }
        override func mouseUp(with event: NSEvent) {
            if isEnabled, let perform = runs?.action(at: convert(event.locationInWindow, from: nil)) {
                alphaValue = 1
                perform()
            } else {
                super.mouseUp(with: event)
            }
        }
        func fitRuns(_ width: CGFloat, indent: CGFloat) {
            // The visible TextKit object also serves timestamp hit testing.
            if let runs {
                _ = runs.measure(width, limit: 2, firstLineIndent: indent)
            } else if self.indent != indent {
                label.indentFirstCommentLine(indent)
                self.indent = indent
                needsDisplay = true
            }
        }
        @objc private func trigger() { activate?() }
        override func mouseEntered(with event: NSEvent) { hovered = true }
        override func mouseExited(with event: NSEvent) { hovered = false }
        override func draw(_ dirtyRect: NSRect) {
            if hovered && isEnabled {
                let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
                PlainReplyPreview.accent.withAlphaComponent(0.12).setFill()
                shape.fill()
                PlainReplyPreview.accent.withAlphaComponent(0.44).setStroke()
                shape.stroke()
            }
            if let runs { runs.draw() }
            else {
                var text = bounds
                // Only the nickname may truncate. Keep the badge and separator next to the message.
                if isName, let textColor {
                    text.size.width = max(0, text.width - PlainReplyPreview.colonWidth)
                    PlainReplyPreview.colon.draw(at: NSPoint(x: text.maxX, y: text.minY),
                        withAttributes: [.font: PlainReplyPreview.nameFont, .foregroundColor: textColor])
                }
                if uploader && text.width >= PlainReplyPreview.badgeSpace {
                    text.size.width -= PlainReplyPreview.badgeSpace
                    let badge = UploaderBadge.size
                    BadgeArt.uploader.draw(in: NSRect(x: text.maxX + 4, y: round(bounds.midY - badge.height / 2),
                                                       width: badge.width, height: badge.height),
                                           from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                }
                if isLink { text = text.insetBy(dx: 4, dy: 1) }
                label.draw(with: text, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], context: nil)
            }
        }
    }
}
