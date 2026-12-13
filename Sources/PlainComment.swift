import SwiftUI

@MainActor struct PlainComment {
    let actions: ReplyActions
    let player: Playback
    let highlights: [Comment]
    let limit: Int
    let expanded: Bool
    let toggle: () -> Void
    let open: (Comment) -> Void

    // Measure with the actual wrapping cell including paragraph breaks.
    final class TextButton: ReplyButton {
        var runs: CommentRuns?
        var seek: ((Int) -> Void)?
        override var isFlipped: Bool { true }
        override func draw(_ dirtyRect: NSRect) {
            if let runs { runs.draw() }
            else { super.draw(dirtyRect) }
        }
        override func mouseUp(with event: NSEvent) {
            if isEnabled, let seconds = runs?.time(at: convert(event.locationInWindow, from: nil)) {
                alphaValue = 1
                seek?(seconds)
            } else {
                super.mouseUp(with: event)
            }
        }
        let label = NSTextField(wrappingLabelWithString: "")
        override init(frame: NSRect) {
            super.init(frame: frame)
            isBordered = false
            title = ""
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
        private var pictures = [CommentPhoto]()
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
            else if sender is CommentPhoto { PhotoGallery.open(entry.pictures, at: sender.tag, in: window) }
        }

        func matches(_ entry: Comment) -> Bool {
            (footer != nil) == (entry.replyLinkTitle() != nil) && pictures.count == entry.pictures.count
        }

        func update(_ next: PlainComment, size: Size, enabled: Bool) {
            self.size = size
            let old = row?.actions.entry
            let entry = next.actions.entry
            header.bind(entry, library: next.actions.library, enabled: enabled)
            let player = next.player
            let duration = !player.ready || player.video.live || player.window == nil
                ? 0 : player.clock.duration
            if old?.text != entry.text || old?.pieces != entry.pieces || self.duration != duration || row?.limit != next.limit {
                self.duration = duration
                message.label.isHidden = !entry.pieces.isEmpty
                if entry.pieces.isEmpty {
                    message.runs = nil
                    message.seek = nil
                    message.setAccessibilityCustomActions([])
                    message.label.stringValue = entry.text
                } else {
                    let aid = next.actions.oid
                    let seek: (Int) -> Void = { [weak player] seconds in
                        guard let player, player.ready, !player.video.live, player.window != nil, player.aid == aid,
                              Double(seconds) <= player.clock.duration else { return }
                        player.seek(Double(seconds))
                    }
                    message.seek = seek
                    message.runs = CommentRuns(entry.pieces, duration: duration, button: message, seek: seek)
                }
                message.setAccessibilityLabel(entry.text)
                message.needsDisplay = true
            }
            if old?.pictures != entry.pictures {
                while pictures.count > entry.pictures.count { pictures.removeLast().removeFromSuperview() }
                for (index, source) in entry.pictures.enumerated() {
                    let picture: CommentPhoto
                    if index < pictures.count { picture = pictures[index] }
                    else {
                        picture = CommentPhoto()
                        pictures.append(picture)
                        addSubview(picture)
                    }
                    picture.target = self
                    picture.action = #selector(activate(_:))
                    picture.tag = index
                    picture.bind(source)
                    picture.setAccessibilityLabel("查看第 \(index + 1) 张图片，共 \(entry.pictures.count) 张")
                    picture.isEnabled = enabled
                }
            }
            for picture in pictures { picture.isEnabled = enabled }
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

        static func size(entry: Comment, highlights: [Comment], width: CGFloat, limit: Int,
                         expanded: Bool, label: NSTextField) -> Size {
            let w = max(1, width - CommentHeader.indent)
            let h: CGFloat
            let overflow: Bool
            if entry.pieces.isEmpty {
                let rect = NSRect(x: 0, y: 0, width: w + 4, height: .greatestFiniteMagnitude)
                label.stringValue = entry.text
                label.maximumNumberOfLines = 0
                let full = ceil(label.cell!.cellSize(forBounds: rect).height)
                label.maximumNumberOfLines = limit
                let shown = limit == 0 ? full : ceil(label.cell!.cellSize(forBounds: rect).height)
                h = expanded ? full : shown
                overflow = shown + 1 < full
            } else {
                let runs = CommentRuns(entry.pieces, duration: 0, button: nil)
                let result = runs.measure(w, limit: expanded ? 0 : limit)
                h = result.height
                overflow = expanded || result.overflow
            }
            let columns = max(1, Int((w + 8) / 104))
            let photos = entry.pictures.isEmpty ? 0 : CGFloat((entry.pictures.count - 1) / columns) * 104 + 103
            let preview = entry.replyLinkTitle() == nil ? nil : PlainReplyPreview.measure(w, highlights: highlights)
            return Size(name: entry.byline.hasDetails ? 37 : CommentHeader.nameHeight, text: h,
                        overflow: overflow, columns: columns, photos: photos,
                        actions: max(17, ceil(ReplyActions.Bar.font.pointSize * 1.6)), preview: preview)
        }
        private var size: Size?
        override func layout() {
            super.layout()
            guard let row, let size else { return }
            #if SCROLL_CHECK
                let start = CACurrentMediaTime()
                defer { ScrollTrace.event("row", start) }
            #endif
            let left = CommentHeader.indent
            let w = max(1, bounds.width - left)
            header.frame = .init(x: 0, y: 0, width: bounds.width, height: row.actions.entry.byline.hasDetails ? 40 : 31)
            let limit = row.expanded ? 0 : row.limit
            let text = message.label
            if text.maximumNumberOfLines != limit { text.maximumNumberOfLines = limit }
            let inset: CGFloat = message.runs == nil ? 2 : 0
            if let runs = message.runs { _ = runs.measure(w, limit: limit) }
            message.frame = .init(x: left - inset, y: size.name + 10, width: w + 2 * inset, height: size.text)
            disclosure.isHidden = !size.overflow
            if size.overflow {
                let width = min(w, ceil(disclosure.attributedTitle.size().width) + 10)
                disclosure.frame = .init(x: left - 5, y: message.frame.maxY + 2, width: width, height: 17)
            }
            for (i, picture) in pictures.enumerated() {
                picture.frame = .init(x: left + CGFloat(i % size.columns) * 104,
                                      y: size.afterText + 7 + CGFloat(i / size.columns) * 104, width: 96, height: 96)
            }
            bar.frame = .init(x: left, y: size.afterText + size.photos + 13, width: w, height: size.actions)
            if let footer { footer.frame = .init(x: left, y: bar.frame.maxY + 7, width: w, height: size.footer - 7) }
            separator.frame = .init(x: 0, y: bounds.height - 15, width: bounds.width, height: 1)
        }
    }

    struct Size {
        let name, text: CGFloat
        let overflow: Bool
        let columns: Int
        let photos, actions: CGFloat
        let preview: PlainReplyPreview.Metrics?
        var footer: CGFloat { preview.map { $0.height + 7 } ?? 0 }
        var afterText: CGFloat { name + 10 + text + (overflow ? 17 : 0) }
        var height: CGFloat { afterText + photos + 13 + actions + footer + 32 }
    }
}
