import SwiftUI

// The timeline already recycles posts. Give each small album a single layout
// node and update the tile layers directly as decoded images arrive.
struct TimelineAlbum: NSViewRepresentable {
    let sources: [String]
    let open: (Int) -> Void
    private static let tile: CGFloat = 154
    private static let spacing: CGFloat = 8
    private static func columns(_ width: CGFloat) -> Int {
        max(1, Int((width + spacing) / (tile + spacing)))
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Album, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite else { return nil }
        return CGSize(width: width, height: Self.height(width, sources.count))
    }
    private static func height(_ width: CGFloat, _ count: Int) -> CGFloat {
        let n = columns(width)
        return max(0,CGFloat((count+n-1)/n) * (tile+spacing) - spacing)
    }

    func makeNSView(context: Context) -> Album { Album() }

    func updateNSView(_ album: Album, context: Context) {
        bind(album)
    }
    func bind(_ album: Album) {
        album.open = open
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
        album.open = nil
        album.cancel()
        // Keep at most two nine-photo grids' worth of buttons. Cancel the
        // old loads before releasing their tiles to another post.
        while recycled.count < 18, let tile = album.tiles.popLast() {
            guard !tile.isHighlighted else { continue }
            tile.removeFromSuperview()
            tile.reset()
            recycled.append(tile)
        }
    }

    private static var recycled: [Tile] = []

    final class Album: NSView {
        var sources = [String]()
        func height(_ width: CGFloat) -> CGFloat { TimelineAlbum.height(width, sources.count) }
        fileprivate var tiles = [Tile]()
        var workers = [Task<Void, Never>]()
        func cancel() {
            workers.forEach { $0.cancel() }
            workers.removeAll()
        }
        func reset() {
            cancel()
            sources = []
            for tile in tiles { tile.reset() }
        }
        var open: ((Int) -> Void)?
        override var isFlipped: Bool { true }
        @objc func selectPhoto(_ sender: NSButton) { open?(sender.tag) }

        override func layout() {
            super.layout()
            let count = columns(bounds.width)
            let step = tile + spacing
            for (index, button) in tiles.enumerated() {
                button.frame = CGRect(x: CGFloat(index % count) * step, y: CGFloat(index / count) * step,
                                      width: tile, height: tile)
            }
        }
    }

    fileprivate final class Tile: NSButton {
        private let photo = CALayer()
        override init(frame: NSRect) {
            super.init(frame: frame)
            title = ""
            isBordered = false
            wantsLayer = true
            photo.masksToBounds = true
            photo.contentsGravity = .resizeAspectFill
            photo.cornerRadius = 8
            photo.backgroundColor = NSColor.gray.withAlphaComponent(0.1).cgColor
            photo.frame = CGRect(x: 0, y: 0, width: tile, height: tile)
            photo.actions = ["contents": NSNull(), "borderWidth": NSNull()]
            photo.borderColor = NSColor(Color.bili).cgColor
            layer?.addSublayer(photo)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseEnteredAndExited],
                                           owner: self))
        }
        required init?(coder: NSCoder) { fatalError() }
        override func mouseEntered(with event: NSEvent) { photo.borderWidth = 2 }
        override func mouseExited(with event: NSEvent) { photo.borderWidth = 0 }
        func reset() {
            target = nil
            photo.contents = nil
            photo.borderWidth = 0
            image = nil
        }
        func showCached(_ url: String) -> Bool {
            photo.borderWidth = 0
            photo.contents = ImageStore.shared.cachedBitmap(url + "@400")
            image = nil
            return photo.contents != nil
        }
        func load(_ url: String) async {
            do {
                let bitmap = try await ImageStore.shared.loadBitmap(url, width: 400)
                if !Task.isCancelled { photo.contents = bitmap }
            } catch {
                if !Task.isCancelled {
                    image = NSImage(systemSymbolName: "photo", accessibilityDescription: "无法加载图片")
                }
            }
        }
    }
}
