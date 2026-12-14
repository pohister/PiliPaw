import SwiftUI

// The timeline already recycles posts. Give each small album a single layout
// node and update the tile layers directly as decoded images arrive.
struct TimelineAlbum: NSViewRepresentable {
    let sources: [String]
    var tile: CGFloat = 154
    var openDetail: (() -> Void)?
    let open: (Int) -> Void
    private static let spacing: CGFloat = 8
    private static func columns(_ width: CGFloat, tile: CGFloat) -> Int {
        max(1, Int((width + spacing) / (tile + spacing)))
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Album, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite else { return nil }
        return CGSize(width: width, height: Self.height(width, sources.count, tile: tile))
    }
    private static func height(_ width: CGFloat, _ count: Int, tile: CGFloat) -> CGFloat {
        let n = columns(width, tile: tile)
        return max(0,CGFloat((count+n-1)/n) * (tile+spacing) - spacing)
    }

    func makeNSView(context: Context) -> Album { Album() }

    func updateNSView(_ album: Album, context: Context) {
        bind(album, enabled: context.environment.isEnabled)
    }
    func bind(_ album: Album, enabled: Bool = true) {
        if album.tile != tile { album.tile = tile; album.needsLayout = true }
        album.open = open
        album.openDetail = enabled ? openDetail : nil
        album.enabled = enabled
        guard album.sources != sources else { return }
        album.cancel()
        album.sources = sources
        while album.tiles.count > sources.count { album.tiles.removeLast().removeFromSuperview() }
        var missing = [(Tile, String)]()
        for (index, url) in sources.enumerated() {
            if index == album.tiles.count {
                let tile = Self.recycled.popLast() ?? Tile()
                album.addSubview(tile)
                album.tiles.append(tile)
            }
            let tile = album.tiles[index]
            tile.tag = index
            tile.isEnabled = enabled
            tile.target = album
            tile.action = #selector(Album.selectPhoto(_:))
            tile.setAccessibilityLabel("查看第 \(index + 1) 张图片，共 \(sources.count) 张")
            if !tile.showCached(url) { missing.append((tile, url)) }
        }
        album.needsLayout = true
        // Match the thumbnail decoder's three lanes. A nine-picture post
        // need not compete with the next post for every CDN connection.
        let count = min(3, missing.count)
        album.workers = (0..<count).map { lane in
            Task {
                for i in stride(from: lane, to: missing.count, by: count) {
                    guard !Task.isCancelled else { return }
                    let (tile, url) = missing[i]
                    await tile.load(url)
                }
            }
        }
    }

    static func dismantleNSView(_ album: Album, coordinator: ()) {
        album.reset()
        // Keep at most two nine-photo grids' worth of buttons. Cancel the
        // old loads before releasing their tiles to another post.
        while recycled.count < 18, let tile = album.tiles.popLast() {
            guard !tile.isHighlighted else { continue }
            tile.removeFromSuperview()
            recycled.append(tile)
        }
    }

    private static var recycled: [Tile] = []

    final class Album: NSView {
        var sources = [String]()
        fileprivate var tile: CGFloat = 154
        var enabled = true {
            didSet { if enabled != oldValue { for button in tiles { button.isEnabled = enabled } } }
        }
        func height(_ width: CGFloat) -> CGFloat { TimelineAlbum.height(width, sources.count, tile: tile) }
        fileprivate var tiles = [Tile]()
        var workers = [Task<Void, Never>]()
        func cancel() {
            workers.forEach { $0.cancel() }
            workers.removeAll()
        }
        func reset() {
            cancel()
            open = nil
            openDetail = nil
            sources = []
            for tile in tiles { tile.reset() }
        }
        var open: ((Int) -> Void)?
        var openDetail: (() -> Void)?
        override var isFlipped: Bool { true }
        @objc func selectPhoto(_ sender: NSButton) { open?(sender.tag) }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { openDetail != nil && enabled }

        override func mouseUp(with event: NSEvent) {
            let point = convert(event.locationInWindow, from: nil)
            guard enabled, let openDetail, bounds.contains(point),
                  let last = tiles.last(where: { $0.frame.minY <= point.y && point.y < $0.frame.maxY }),
                  point.x >= last.frame.maxX else { return }
            openDetail()
        }

        override func layout() {
            super.layout()
            let count = columns(bounds.width, tile: tile)
            let step = tile + spacing
            for (index, button) in tiles.enumerated() {
                button.frame = CGRect(x: CGFloat(index % count) * step, y: CGFloat(index / count) * step,
                                      width: tile, height: tile)
            }
        }
    }

    fileprivate final class Tile: NSButton {
        private let photo = CALayer()
        private var badge: NSTextField?
        override var isFlipped: Bool { true }
        override init(frame: NSRect) {
            super.init(frame: frame)
            title = ""
            isBordered = false
            wantsLayer = true
            photo.masksToBounds = true
            photo.contentsGravity = .resizeAspectFill
            photo.cornerRadius = 8
            photo.backgroundColor = NSColor.gray.withAlphaComponent(0.1).cgColor
            photo.actions = ["contents": NSNull(), "contentsRect": NSNull(), "borderWidth": NSNull(),
                             "bounds": NSNull(), "position": NSNull()]
            photo.borderColor = NSColor(Color.bili).cgColor
            layer?.addSublayer(photo)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseEnteredAndExited],
                                           owner: self))
        }
        required init?(coder: NSCoder) { fatalError() }
        override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
        override func layout() {
            super.layout()
            photo.frame = bounds
            badge?.frame = NSRect(x: bounds.maxX - 38, y: bounds.maxY - 22, width: 32, height: 16)
        }
        override func mouseEntered(with event: NSEvent) { photo.borderWidth = 2 }
        override func mouseExited(with event: NSEvent) { photo.borderWidth = 0 }
        func reset() {
            target = nil
            show(nil)
            photo.borderWidth = 0
            image = nil
        }
        func showCached(_ url: String) -> Bool {
            photo.borderWidth = 0
            show(ImageStore.shared.cachedAsset(url, width: 400, use: .album))
            image = nil
            return photo.contents != nil
        }
        private func show(_ asset: ImageAsset?) {
            photo.contents = asset?.poster
            guard let asset, asset.isLong else {
                photo.contentsRect = CGRect(x: 0, y: 0, width: 1, height: 1)
                badge?.isHidden = true
                return
            }
            let height = CGFloat(asset.poster.width) / CGFloat(asset.poster.height)
            photo.contentsRect = CGRect(x: 0, y: 0, width: 1, height: height)
            if badge == nil {
                let tag = NSTextField(labelWithString: "长图")
                tag.font = .systemFont(ofSize: 10, weight: .medium)
                tag.textColor = .white
                tag.alignment = .center
                tag.wantsLayer = true
                tag.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.58).cgColor
                tag.layer?.cornerRadius = 4
                tag.setAccessibilityElement(false)
                addSubview(tag)
                badge = tag
                needsLayout = true
            }
            badge?.isHidden = false
        }
        func load(_ url: String) async {
            do {
                let asset = try await ImageStore.shared.loadAsset(url, width: 400, use: .album)
                if !Task.isCancelled { show(asset) }
            } catch {
                if !Task.isCancelled {
                    image = NSImage(systemSymbolName: "photo", accessibilityDescription: "无法加载图片")
                }
            }
        }
    }
}
