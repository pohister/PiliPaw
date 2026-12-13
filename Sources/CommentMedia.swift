import AppKit

// Only the first visual line shares space with a separate, clickable author.
// Following lines, including explicit paragraphs, use the whole preview width.
extension NSMutableAttributedString {
    func indentFirstCommentLine(_ amount: CGFloat) {
        let style = NSMutableParagraphStyle()
        style.firstLineHeadIndent = amount
        addAttribute(.paragraphStyle, value: style, range: (string as NSString).paragraphRange(for: .init()))
    }
}

// The same TextKit layout draws the message and resolves a click to a timestamp.
// Keep the attachment size stable when the decoded sticker replaces its placeholder.
@MainActor final class CommentRuns {
    // Give TextKit the attachment's descent as part of its cell metrics.
    // A baselineOffset attribute instead adds that descent to the whole line.
    private final class StickerCell: NSTextAttachmentCell {
        override func cellBaselineOffset() -> NSPoint {
            .init(x: 0, y: -(cellSize().height - 10) / 2)
        }
    }
    private let storage = NSTextStorage()
    private var indent: CGFloat = 0
    private let layout = NSLayoutManager()
    private let container = NSTextContainer()
    private var tasks = [Task<Void, Never>]()
    private static let time = NSAttributedString.Key("PiliPlus.time")
    private var times = [(String, Int)]()

    init(_ pieces: [Comment.Piece], duration: Double, button: NSButton?,
         font: NSFont? = nil, seek: @escaping (Int) -> Void = { _ in }) {
        container.lineFragmentPadding = 0
        container.lineBreakMode = .byTruncatingTail
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        let text = NSMutableAttributedString(string: "")
        var missing = [String: [(NSTextAttachmentCell, CGFloat, String)]]()
        for piece in pieces {
            switch piece {
            case .text(let value): text.append(NSAttributedString(string: value, attributes: [.foregroundColor: NSColor.labelColor]))
            case let .timestamp(label, seconds):
                let start = text.length
                text.append(NSAttributedString(string: label, attributes: [.foregroundColor: NSColor.labelColor]))
                if duration > 0, Double(seconds) <= duration {
                    text.addAttributes([Self.time: seconds, .foregroundColor: NSColor.systemBlue],
                        range: NSRange(location: start, length: text.length - start))
                    times.append((label, seconds))
                }
            case let .sticker(name, url, large):
                let side: CGFloat = large ? 36 : 18
                let bitmap = button == nil ? nil : ImageStore.shared.cachedBitmap(url + "@96")
                let cell = StickerCell(imageCell: Self.sticker(bitmap, side: side))
                let attachment = NSTextAttachment()
                attachment.attachmentCell = cell
                text.append(NSAttributedString(attachment: attachment))
                if button != nil, bitmap == nil { missing[url, default: []].append((cell, side, name)) }
            }
        }
        text.addAttribute(.font, value: font ?? NSFont.preferredFont(forTextStyle: .body), range: .init(location: 0, length: text.length))
        storage.setAttributedString(text)
        guard let button else { return }
        button.setAccessibilityCustomActions(times.map { label, seconds in
            NSAccessibilityCustomAction(name: "跳转到 \(label)") { seek(seconds); return true }
        })
        for (url, cells) in missing {
            tasks.append(Task { [weak button] in
                let image: CGImage?
                do { image = try await ImageStore.shared.loadBitmap(url, width: 96) }
                catch { image = nil }
                guard !Task.isCancelled else { return }
                for (cell, side, label) in cells {
                    cell.image = Self.sticker(image, side: side, fallback: label)
                }
                button?.needsDisplay = true
            })
        }
    }
    deinit { for task in tasks { task.cancel() } }

    private static func sticker(_ image: CGImage?, side: CGFloat, fallback: String = "●") -> NSImage {
        let size = NSSize(width: side, height: side)
        if let image { return NSImage(cgImage: image, size: size) }
        return NSImage(size: size, flipped: false) { box in
            let label = fallback as NSString
            let font = NSFont.systemFont(ofSize: min(side * 0.7, side / CGFloat(max(1, label.length))))
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.secondaryLabelColor]
            let size = label.size(withAttributes: attrs)
            label.draw(at: .init(x: box.midX - size.width / 2, y: box.midY - size.height / 2), withAttributes: attrs)
            return true
        }
    }

    // A sticker's location is its bottom. Recover the shared text baseline
    // even when the first glyph is the image itself.
    var firstBaseline: CGFloat {
        guard layout.numberOfGlyphs > 0 else { return 0 }
        let index = layout.characterIndexForGlyph(at: 0)
        let attachment = storage.attribute(.attachment, at: index, effectiveRange: nil) as? NSTextAttachment
        return layout.location(forGlyphAt: 0).y + (attachment?.attachmentCell?.cellBaselineOffset().y ?? 0)
    }

    func measure(_ width: CGFloat, limit: Int, firstLineIndent: CGFloat = 0) -> (height: CGFloat, overflow: Bool) {
        if indent != firstLineIndent {
            storage.indentFirstCommentLine(firstLineIndent)
            indent = firstLineIndent
        }
        let size = NSSize(width: width, height: .greatestFiniteMagnitude)
        if container.size != size { container.size = size }
        if container.maximumNumberOfLines != limit { container.maximumNumberOfLines = limit }
        let glyphs = layout.glyphRange(for: container)
        let height = ceil(layout.usedRect(for: container).height)
        guard limit > 0, glyphs.length > 0 else { return (height, false) }
        let end = NSMaxRange(glyphs)
        return (height, end < layout.numberOfGlyphs || layout.truncatedGlyphRange(inLineFragmentForGlyphAt: end - 1).length > 0)
    }

    func draw() {
        layout.drawGlyphs(forGlyphRange: layout.glyphRange(for: container), at: .zero)
    }

    func time(at point: CGPoint) -> Int? {
        guard !times.isEmpty else { return nil }
        let index = layout.glyphIndex(for: point, in: container)
        guard NSLocationInRange(index, layout.glyphRange(for: container)),
              !NSLocationInRange(index, layout.truncatedGlyphRange(inLineFragmentForGlyphAt: index)),
              layout.boundingRect(forGlyphRange: .init(location: index, length: 1), in: container).contains(point)
        else { return nil }
        return storage.attribute(Self.time, at: layout.characterIndexForGlyph(at: index), effectiveRange: nil) as? Int
    }
}

@MainActor final class CommentPhoto: ReplyActions.Item {
    private var load: Task<Void, Never>?
    private let photo = CALayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        layer?.cornerRadius = 8
        layer?.masksToBounds = true
        imagePosition = .imageOnly
        photo.frame = bounds
        photo.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        photo.contentsGravity = .resizeAspectFill
        photo.masksToBounds = true
        photo.backgroundColor = NSColor.gray.withAlphaComponent(0.09).cgColor
        photo.actions = ["contents": NSNull()]
        layer?.addSublayer(photo)
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { load?.cancel() }

    func bind(_ source: String) {
        load?.cancel()
        image = nil
        photo.contents = ImageStore.shared.cachedBitmap(source + "@400")
        if photo.contents == nil {
            load = Task { [weak self] in
                do {
                    let bitmap = try await ImageStore.shared.loadBitmap(source, width: 400)
                    if !Task.isCancelled { self?.photo.contents = bitmap }
                } catch {
                    if !Task.isCancelled { self?.image = NSImage(systemSymbolName: "photo", accessibilityDescription: nil) }
                }
            }
        }
    }
}
