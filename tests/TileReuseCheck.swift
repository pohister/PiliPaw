// Compile only with Sources/TimelineAlbum.swift. Deliberately delay the old album’s image requests.
import SwiftUI

struct ImageAsset {
    enum Use { case album }
    let poster: CGImage
    let isLong = false
}

@MainActor final class ImageStore {
    static let shared = ImageStore()
    var oldLoads = [CheckedContinuation<CGImage,Never>]()
    let old = ImageStore.bitmap(0.2), fresh = ImageStore.bitmap(0.8)
    static func bitmap(_ gray: CGFloat) -> CGImage {
        let ctx = CGContext(data: nil, width: 5, height: 5, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(gray: gray, alpha: 1)
        ctx.fill(.init(x: 0, y: 0, width: 5, height: 5))
        return ctx.makeImage()!
    }
    func cachedAsset(_ key: String, width: Int, use: ImageAsset.Use) -> ImageAsset? {
        key.hasPrefix("fresh") ? ImageAsset(poster: fresh) : nil
    }
    func loadAsset(_ key: String, width: Int, use: ImageAsset.Use) async throws -> ImageAsset {
        ImageAsset(poster: await withCheckedContinuation { oldLoads.append($0) })
    }
}
extension Color { static let bili = Color.pink }

@main struct TileReuseCheck {
    @MainActor static func main() async {
        _ = NSApplication.shared
        let store = ImageStore.shared
        var tapped = [Int]()
        let host = NSHostingView(rootView: AnyView(TimelineAlbum(sources: (0..<9).map { "old\($0)" }, open: { _ in fatalError("old action") })))
        host.frame = .init(x: 0, y: 0, width: 550, height: 500)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        func controls(_ v: NSView) -> [NSButton] {
            if let b = v as? NSButton { return [b] }
            return v.subviews.flatMap(controls)
        }
        func refresh() async {
            host.layoutSubtreeIfNeeded()
            try! await Task.sleep(for: .milliseconds(90))
        }
        await refresh()
        let old = controls(host)
        print("started", old.count, store.oldLoads.count)
        check(old.count == 9 && store.oldLoads.count == 3)
        host.rootView = AnyView(EmptyView())
        await refresh()
        host.rootView = AnyView(TimelineAlbum(sources: ["fresh0", "fresh1", "fresh2", "fresh3"]) { tapped.append($0) })
        await refresh()
        let fresh = controls(host).sorted { $0.tag < $1.tag }
        check(fresh.count == 4 && fresh.allSatisfy { old.contains($0) })
        for c in store.oldLoads { c.resume(returning: store.old) }
        await refresh()
        for (i,b) in fresh.enumerated() {
            check(b.tag == i && b.accessibilityLabel() == "查看第 \(i+1) 张图片，共 4 张")
            check(b.frame.size == .init(width: 154, height: 154))
            check(b.layer?.sublayers?.contains(where: { ($0.contents as AnyObject?) === store.fresh }) == true)
            check(b.sendAction(b.action, to: b.target))
        }
        check(tapped == [0,1,2,3])
        print("PASS 9→4: reused buttons, labels, 154pt hit areas, rebound actions, old delayed loads rejected")
    }
}

func check(_ ok: Bool, line: Int = #line) {
    if !ok { print("FAILED at line",line); exit(1) }
}
