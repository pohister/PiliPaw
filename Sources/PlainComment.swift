import SwiftUI

@MainActor struct PlainComment {
    let actions: ReplyActions
    let player: Playback?
    let display: CommentDisplay
    let highlights: [Comment]
    let limit: Int
    let expanded: Bool
    let toggle: () -> Void
    let open: (Comment) -> Void

    final class TextButton: ReplyButton {
        var runs: CommentRuns?
        override var isFlipped: Bool { true }
        override func draw(_ dirtyRect: NSRect) {
            if let runs { runs.draw() }
            else { super.draw(dirtyRect) }
        }
        override func mouseUp(with event: NSEvent) {
            if isEnabled, let perform = runs?.action(at: convert(event.locationInWindow, from: nil)) {
                alphaValue = 1
                perform()
            } else {
                super.mouseUp(with: event)
            }
        }
        // Timeline highlights need a plain label. Comment rows draw their
        // measured TextKit runs directly, so they skip this extra view.
        lazy var label: NSTextField = {
            let label = NSTextField(wrappingLabelWithString: "")
            label.isBordered = false
            label.isEditable = false
            label.drawsBackground = false
            label.font = NSFont.preferredFont(forTextStyle: .body)
            label.cell?.wraps = true
            label.lineBreakMode = .byWordWrapping
            label.cell?.truncatesLastVisibleLine = true
            label.autoresizingMask = [.width, .height]
            label.frame = bounds
            label.setAccessibilityElement(false)
            addSubview(label)
            return label
        }()
        override init(frame: NSRect) {
            super.init(frame: frame)
            isBordered = false
            title = ""
        }
        required init?(coder: NSCoder) { fatalError() }
        override func hitTest(_ point: NSPoint) -> NSView? {
            super.hitTest(point) == nil ? nil : self
        }
    }

    final class Row: NSView {
        private let header = CommentHeader()
        private let message = TextButton()
        private let disclosure = ReplyActions.Item()
        private let bar = ReplyActions.Bar()
        private let separator = NSBox()
        private var footer: PlainReplyPreview?
        private var row: PlainComment?
        private var duration: Double = 0
        private var album: CommentAlbum?
        override var isFlipped: Bool { true }

        override init(frame: NSRect) {
            super.init(frame: frame)
            addSubview(header)
            for button in [message, disclosure] {
                button.target = self
                button.action = #selector(activate(_:))
                button.isBordered = false
                button.title = ""
                addSubview(button)
            }
            disclosure.font = ReplyActions.Bar.font
            disclosure.alignment = .center
            disclosure.contentTintColor = .linkColor
            addSubview(bar)
            separator.boxType = .separator
            addSubview(separator)
        }
        required init?(coder: NSCoder) { fatalError() }

        @objc private func activate(_ sender: NSButton) {
            guard let row else { return }
            let entry = row.actions.entry
            if sender === message { row.open(entry) }
            else if sender === disclosure { row.toggle() }
        }

        func matches(_ entry: Comment) -> Bool {
            (footer != nil) == (entry.replyLinkTitle() != nil) && (album == nil) == entry.pictures.isEmpty
        }

        func update(_ next: PlainComment, size: Size, enabled: Bool) {
            if self.size?.guides != size.guides {
                needsDisplay = true
                setAccessibilityHelp(size.guides.map { "第 \($0.depth) 层回复" })
            }
            self.size = size
            let old = row?.actions.entry
            let entry = next.actions.entry
            header.bind(entry, library: next.actions.library, enabled: enabled)
            let player = next.player
            let duration: Double
            if let player, player.ready, !player.video.live, player.window != nil, player.aid == next.actions.oid {
                duration = player.clock.duration
            } else { duration = 0 }
            if old?.text != entry.text || old?.pieces != entry.pieces || self.duration != duration || row?.limit != next.limit {
                self.duration = duration
                let aid = next.actions.oid
                message.runs = CommentRuns(Self.content(entry), duration: duration, button: message,
                                           library: next.actions.library) { [weak player] seconds in
                    guard let player, player.ready, !player.video.live, player.window != nil, player.aid == aid,
                          Double(seconds) <= player.clock.duration else { return }
                    player.seek(Double(seconds))
                }
                message.setAccessibilityLabel(entry.text)
                message.needsDisplay = true
            }
            if !entry.pictures.isEmpty {
                let pictures = album ?? CommentAlbum()
                if album == nil { addSubview(pictures); album = pictures }
                pictures.bind(entry.pictures, display: next.display, enabled: enabled) { next.open(entry) }
            } else if let album {
                album.removeFromSuperview()
                self.album = nil
            }
            row = next
            message.isEnabled = enabled
            disclosure.isEnabled = enabled
            disclosure.title = next.expanded ? "收起" : "显示更多"
            bar.update(next.actions, enabled: enabled)
            if let metrics = size.preview, let title = entry.replyLinkTitle() {
                let preview = footer ?? PlainReplyPreview()
                if footer == nil { addSubview(preview); footer = preview }
                preview.update(library: next.actions.library, entry: entry, highlights: next.highlights,
                               title: title, player: player, duration: duration, metrics: metrics, open: next.open)
            } else {
                footer?.removeFromSuperview()
                footer = nil
            }
            needsLayout = true
        }

        // Use the same line breaking for measurement, drawing and hit testing.
        // Measuring a separate text field twice per plain reply stalls cold pages.
        private static func content(_ entry: Comment) -> [Comment.Piece] {
            entry.pieces.isEmpty ? [.text(entry.text)] : entry.pieces
        }

        static func size(entry: Comment, highlights: [Comment], width: CGFloat, limit: Int,
                         expanded: Bool, guides: ReplyGuides? = nil) -> Size {
            let w = max(1, width - (guides?.width ?? 0) - CommentHeader.indent)
            let runs = CommentRuns(content(entry), duration: 0, button: nil)
            let result = runs.measure(w, limit: expanded ? 0 : limit)
            let photos = entry.pictures.isEmpty ? 0 : CommentPictureLayout(entry.pictures, width: w).height + 7
            let preview = entry.replyLinkTitle() == nil ? nil : PlainReplyPreview.measure(w, highlights: highlights)
            let name = guides == nil ? CommentHeader.nameHeight : 25
            return Size(guides: guides, name: entry.byline.hasDetails ? 37 : name, text: result.height,
                        overflow: expanded || result.overflow, photos: photos,
                        actions: max(17, ceil(ReplyActions.Bar.font.pointSize * 1.6)), preview: preview)
        }
        private var size: Size?
        override func draw(_ dirtyRect: NSRect) {
            size?.guides?.draw(height: max(0, bounds.height - 32))
        }
        override func layout() {
            super.layout()
            guard let row, let size else { return }
            #if SCROLL_CHECK
                let start = CACurrentMediaTime()
                defer { ScrollTrace.event("row", start) }
            #endif
            let insetX = size.guides?.width ?? 0
            let left = insetX + CommentHeader.indent
            let w = max(1, bounds.width - left)
            header.frame = .init(x: insetX, y: 0, width: bounds.width - insetX, height: row.actions.entry.byline.hasDetails ? 40 : CommentHeader.diameter)
            let limit = row.expanded ? 0 : row.limit
            _ = message.runs?.measure(w, limit: limit)
            message.frame = .init(x: left, y: size.name + 10, width: w, height: size.text)
            disclosure.isHidden = !size.overflow
            if size.overflow {
                let width = min(w, ceil(disclosure.attributedTitle.size().width) + 10)
                disclosure.frame = .init(x: left - 5, y: message.frame.maxY + 2, width: width, height: 17)
            }
            album?.frame = .init(x: left, y: size.afterText + 7, width: w, height: size.photos - 7)
            bar.frame = .init(x: left, y: size.afterText + size.photos + 13, width: w, height: size.actions)
            if let footer { footer.frame = .init(x: left, y: bar.frame.maxY + 7, width: w, height: size.footer - 7) }
            separator.frame = .init(x: 0, y: bounds.height - 15, width: bounds.width, height: 1)
        }
    }

    struct Size {
        let guides: ReplyGuides?
        let name, text: CGFloat
        let overflow: Bool
        let photos, actions: CGFloat
        let preview: PlainReplyPreview.Metrics?
        var footer: CGFloat { preview.map { $0.height + 7 } ?? 0 }
        var afterText: CGFloat { name + 10 + text + (overflow ? 17 : 0) }
        var height: CGFloat { afterText + photos + 13 + actions + footer + 32 }
    }
}
