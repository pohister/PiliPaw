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
    private static let action = NSAttributedString.Key("PiliPlus.commentAction")
    private var actions = [(name: String, url: URL?, perform: () -> Void)]()

    init(_ pieces: [Comment.Piece], duration: Double, button: NSButton?, library: Library? = nil,
         font: NSFont? = nil, color: NSColor = .labelColor, seek: @escaping (Int) -> Void = { _ in }) {
        container.lineFragmentPadding = 0
        container.lineBreakMode = .byTruncatingTail
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        let text = NSMutableAttributedString(string: "")
        var missing = [String: [(NSTextAttachmentCell, CGFloat, String)]]()
        func appendAction(_ label: String, named name: String, url: URL? = nil, perform: @escaping () -> Void) {
            text.append(NSAttributedString(string: label, attributes: [
                Self.action: actions.count, .foregroundColor: NSColor.systemBlue
            ]))
            actions.append((name, url, perform))
        }
        for piece in pieces {
            switch piece {
            case .text(let value): text.append(NSAttributedString(string: value, attributes: [.foregroundColor: color]))
            case .link(let link):
                appendAction(link.label, named: "打开\(link.label)", url: link.url) { [weak library] in
                    if let library { link.follow(in: library) }
                }
            case let .timestamp(label, seconds):
                if duration > 0, Double(seconds) <= duration {
                    appendAction(label, named: "跳转到 \(label)") { seek(seconds) }
                } else {
                    text.append(NSAttributedString(string: label, attributes: [.foregroundColor: NSColor.labelColor]))
                }
            case let .sticker(name, url, large):
                let side: CGFloat = large ? 36 : 18
                let asset = button == nil ? nil : ImageStore.shared.cachedAsset(url, width: 96, use: .sticker)
                let cell = StickerCell(imageCell: Self.sticker(asset?.poster, side: side))
                let attachment = NSTextAttachment()
                attachment.attachmentCell = cell
                text.append(NSAttributedString(attachment: attachment))
                if button != nil, asset == nil || asset?.animation != nil { missing[url, default: []].append((cell, side, name)) }
            }
        }
        text.addAttribute(.font, value: font ?? NSFont.preferredFont(forTextStyle: .body), range: .init(location: 0, length: text.length))
        storage.setAttributedString(text)
        guard let button else { return }
        button.setAccessibilityCustomActions(actions.map { action in
            NSAccessibilityCustomAction(name: action.name) { action.perform(); return true }
        })
        for (url, cells) in missing {
            tasks.append(Task { [weak button] in
                @MainActor func paint(_ image: CGImage?) {
                    for (cell, side, label) in cells {
                        cell.image = Self.sticker(image, side: side, fallback: label)
                    }
                    button?.needsDisplay = true
                }
                do {
                    let asset = try await ImageStore.shared.loadAsset(url, width: 96, use: .sticker)
                    guard !Task.isCancelled else { return }
                    paint(asset.poster)
                    await asset.animation?.play(visible: { button?.canAnimateImage == true }) { paint($0) }
                } catch {
                    if !Task.isCancelled { paint(nil) }
                }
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

    func fittingSize(_ width: CGFloat) -> CGSize {
        let result = measure(width, limit: 0)
        return CGSize(width: min(width, ceil(layout.usedRect(for: container).width)), height: result.height)
    }

    func link(at point: CGPoint) -> URL? { actionIndex(at: point).flatMap { actions[$0].url } }
    func action(at point: CGPoint) -> (() -> Void)? { actionIndex(at: point).map { actions[$0].perform } }

    private func actionIndex(at point: CGPoint) -> Int? {
        guard !actions.isEmpty else { return nil }
        let index = layout.glyphIndex(for: point, in: container)
        guard NSLocationInRange(index, layout.glyphRange(for: container)),
              !NSLocationInRange(index, layout.truncatedGlyphRange(inLineFragmentForGlyphAt: index)),
              layout.boundingRect(forGlyphRange: .init(location: index, length: 1), in: container).contains(point)
        else { return nil }
        return storage.attribute(Self.action, at: layout.characterIndexForGlyph(at: index),
                                 effectiveRange: nil) as? Int
    }
}
