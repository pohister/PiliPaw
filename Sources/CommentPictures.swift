import SwiftUI

// Match the upstream grid. A single image keeps its own aspect ratio up to
// the long-image cutoff. Four images use two rows of the three-column size.
struct CommentPictureLayout {
    let columns: Int
    let tile: CGSize
    let height: CGFloat
    private let gap: CGFloat

    @MainActor init(_ pictures: [Comment.Picture], width: CGFloat) {
        let width = min(525, max(1, width))
        gap = min(5, width / 5)
        let third = (width - 2 * gap) / 3
        columns = pictures.count == 1 ? 1 : (pictures.count == 2 || pictures.count == 4 ? 2 : 3)
        if pictures.count == 1, let picture = pictures.first {
            // A newly opened reply has its own CommentDisplay. Reuse the
            // source view's decoded size without limiting the download width.
            let size = picture.hasSize ? picture.dimensions : ImageStore.shared.galleryPreview(picture.url)?.pixelSize
            tile = (size ?? .zero).photoPreview(in: width)
        } else {
            let side = pictures.count == 2 ? (width - gap) / 2 : third
            tile = CGSize(width: side, height: side)
        }
        let rows = (pictures.count + columns - 1) / columns
        height = ceil(CGFloat(rows) * tile.height + CGFloat(max(0, rows - 1)) * gap)
    }
    func frame(_ index: Int) -> CGRect {
        CGRect(x: CGFloat(index % columns) * (tile.width + gap),
               y: CGFloat(index / columns) * (tile.height + gap), width: tile.width, height: tile.height)
    }
}

struct CommentGrid: NSViewRepresentable {
    let pictures: [Comment.Picture]
    let display: CommentDisplay
    var openDetail: (() -> Void)?
    func makeNSView(context: Context) -> CommentAlbum { CommentAlbum() }
    func updateNSView(_ view: CommentAlbum, context: Context) {
        view.bind(pictures, display: display, enabled: context.environment.isEnabled, openDetail: openDetail)
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: CommentAlbum, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite else { return nil }
        return CGSize(width: width, height: CommentPictureLayout(pictures, width: width).height)
    }
}

// The sidebar and nested discussions share the same controls and hit areas.
@MainActor final class CommentAlbum: NSView {
    private var pictures = [Comment.Picture]()
    private var buttons = [CommentPhoto]()
    private weak var display: CommentDisplay?
    private var openDetail: (() -> Void)?
    override var isFlipped: Bool { true }
    func bind(_ items: [Comment.Picture], display: CommentDisplay, enabled: Bool, openDetail: (() -> Void)?) {
        self.openDetail = enabled ? openDetail : nil
        if pictures != items || self.display !== display {
            self.display = display
            pictures = items
            while buttons.count > items.count { buttons.removeLast().removeFromSuperview() }
            for index in items.indices {
                if index == buttons.count {
                    let button = CommentPhoto()
                    button.tag = index
                    button.target = self
                    button.action = #selector(open(_:))
                    addSubview(button)
                    buttons.append(button)
                }
                let button = buttons[index]
                button.setAccessibilityLabel("查看第 \(index + 1) 张图片，共 \(items.count) 张")
            }
            needsLayout = true
        }
        for button in buttons { button.isEnabled = enabled }
    }
    // The child buttons handle the tiles, including their badges. Only the
    // remaining area of the album should open the surrounding discussion.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { openDetail != nil }
    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard bounds.contains(point), !buttons.contains(where: { $0.frame.contains(point) }) else { return }
        openDetail?()
    }
    override func layout() {
        super.layout()
        guard let display, bounds.width > 0 else { return }
        let grid = CommentPictureLayout(pictures, width: bounds.width)
        // Size thumbnails for the actual tile. Share nearby widths in the
        // cache instead of starting a new download on each resize tick.
        let scale = window?.backingScaleFactor ?? 2
        let target = pictures.count == 1 && !pictures[0].hasSize ? min(bounds.width, 525) : grid.tile.width
        let width = Int(ceil(target * scale / 128)) * 128
        for (i, button) in buttons.enumerated() {
            button.frame = grid.frame(i)
            button.bind(pictures[i], display: display, single: pictures.count == 1, width: width)
        }
    }
    @objc private func open(_ sender: NSButton) {
        PhotoGallery.open(pictures.map(\.url), at: sender.tag, in: window, widths: pictures.map(\.width))
    }
}

@MainActor final class CommentPhoto: ReplyActions.Item {
    private var load: Task<Void, Never>?
    private let photo = CALayer()
    private var badge: NSTextField?
    private var long = false
    private var url = ""
    private var requestWidth = 0
    private var animation: AnimatedImage?
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        layer?.cornerRadius = 8
        layer?.masksToBounds = true
        imagePosition = .imageOnly
        photo.contentsGravity = .resizeAspectFill
        photo.masksToBounds = true
        photo.backgroundColor = NSColor.gray.withAlphaComponent(0.09).cgColor
        photo.actions = ["contents": NSNull(), "contentsRect": NSNull(), "bounds": NSNull(), "position": NSNull()]
        layer?.addSublayer(photo)
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { load?.cancel() }

    func bind(_ picture: Comment.Picture, display: CommentDisplay, single: Bool, width: Int) {
        let width = picture.hasSize ? min(picture.width, width) : width
        if url == picture.url && width <= requestWidth {
            if picture.hasSize && long != picture.long {
                long = picture.long
                updateBadge()
                needsLayout = true
            }
            return
        }
        load?.cancel()
        long = picture.hasSize ? picture.long : url == picture.url && long
        let previous = url == picture.url ? photo.contents : nil
        url = picture.url
        image = nil
        animation = nil
        requestWidth = width
        let cached = ImageStore.shared.cachedAsset(picture.url, width: width, use: .picture)
        if !picture.hasSize, let cached { long = cached.isLong }
        photo.contents = cached?.poster ?? previous
        updateBadge()
        load = Task { [weak self, weak display] in
            do {
                let asset: ImageAsset
                if let cached { asset = cached }
                else { asset = try await ImageStore.shared.loadAsset(picture.url, width: width) }
                try Task.checkCancellation()
                // Commit the first bitmap at its natural preview size, even
                // before SwiftUI remeasures the surrounding row.
                if single && !picture.hasSize, let album = self?.superview {
                    self?.setFrameSize(asset.pixelSize.photoPreview(in: album.bounds.width))
                    display?.record(asset.pixelSize, source: picture.url)
                }
                self?.photo.contents = asset.poster
                if !picture.hasSize { self?.long = asset.isLong }
                self?.animation = asset.animation
                self?.updateBadge()
                self?.needsLayout = true
                await asset.animation?.play(visible: { self?.canAnimateImage == true }) { self?.photo.contents = $0 }
            } catch {
                if !Task.isCancelled {
                    self?.image = NSImage(systemSymbolName: "photo", accessibilityDescription: "图片加载失败")
                    self?.toolTip = error.localizedDescription
                }
            }
        }
    }

    private func updateBadge() {
        let kind = animation.map { $0.type == .gif ? "GIF" : "动图" }
        let label = [long ? "长图" : nil, kind].compactMap { $0 }.joined(separator: " · ")
        toolTip = nil
        if label.isEmpty { badge?.isHidden = true; return }
        let tag = badge ?? NSTextField(labelWithString: "")
        if badge == nil {
            tag.font = .systemFont(ofSize: 10, weight: .medium)
            tag.textColor = .white
            tag.alignment = .center
            tag.wantsLayer = true
            tag.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.58).cgColor
            tag.layer?.cornerRadius = 4
            tag.setAccessibilityElement(false)
            addSubview(tag)
            badge = tag
        }
        tag.stringValue = label
        tag.isHidden = false
        needsLayout = true
    }

    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func layout() {
        super.layout()
        photo.frame = bounds
        var area = CGRect(x: 0, y: 0, width: 1, height: 1)
        if long, bounds.width > 0, let image = photo.contents {
            let bitmap = image as! CGImage
            area.size.height = min(1, bounds.height / bounds.width * CGFloat(bitmap.width) / CGFloat(bitmap.height))
        }
        photo.contentsRect = area
        if let badge, !badge.isHidden {
            let width = ceil(badge.intrinsicContentSize.width) + 8
            badge.frame = NSRect(x: bounds.maxX - width - 6, y: bounds.maxY - 22, width: width, height: 16)
        }
    }
    #if CONTRACT_CHECK
        var displayedBitmap: CGImage? { photo.contents.map { $0 as! CGImage } }
        var crop: CGRect { photo.contentsRect }
    #endif
}
