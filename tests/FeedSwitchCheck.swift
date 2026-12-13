import AppKit
import SwiftUI

// Exercise Library.select and the real Feed hierarchy, including cached returns.
// The API fixture stays in this process. Images use ScrollFixture's normal delay.
private final class SwitchFeedFixture: URLProtocol {
    static let lock = NSLock()
    static var reads = 0
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        var data = Object()
        if url.path.hasSuffix("/feed/all") {
            Self.lock.withLock { Self.reads += 1 }
            data["items"] = (1...40).map { i -> Object in
                let author: Object = ["name": "作者 \(i)", "mid": 100+i, "face": "https://fixture.invalid/user-\(i).jpg"]
                let pics = (0..<(i % 4)).map { ["url": "https://fixture.invalid/post-\(i)-\($0).jpg"] }
                let opus: Object = ["summary": ["text": "第 \(i) 条动态"], "pics": pics]
                let video: Object = ["title": "视频 \(i)", "bvid": String(format: "BV%010d", i),
                                     "cover": "https://fixture.invalid/movie-\(i).jpg", "duration_text": "04:15"]
                let major: Object = i.isMultiple(of: 3) ? ["archive": video] : ["opus": opus]
                return ["id_str": String(i), "modules": ["module_author": author, "module_dynamic": ["major": major]]]
            }
        }
        let bytes = try! JSONSerialization.data(withJSONObject: ["code": 0, "data": data])
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
            headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: bytes)
        client?.urlProtocolDidFinishLoading(self)
    }
}

@MainActor enum FeedSwitchCheck {
    static func run() async throws {
        _ = ScrollFixture.bytes
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SwitchFeedFixture.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let library = Library(api: BiliService(session: session))
        library.account = Profile(name: "测试", avatar: "", mid: 42)
        library.bookmarks = (1...60).map { Video(id: "BV\($0)", title: "标题 \($0)") }
        library.select(.saved)
        let frame = NSRect(x: 100, y: 90, width: 1060, height: 740)
        let toolbar = CommandLine.arguments.contains("--toolbar")
        let style: NSWindow.StyleMask = toolbar ? [.titled, .resizable, .fullSizeContentView] : .titled
        let window = NSWindow(contentRect: frame, styleMask: style, backing: .buffered, defer: false)
        let root: NSView
        if toolbar {
            let host = NSHostingView(rootView: NavigationSplitView {
                Text("侧栏")
            } detail: {
                Feed(library: library).pointerControls().navigationTitle("关注动态")
                    .toolbar { Button("刷新", systemImage: "arrow.clockwise", action: library.reload) }
            })
            host.sizingOptions = []
            window.toolbar = NSToolbar(identifier: "timeline")
            root = host
        } else {
            let host = NSHostingView(rootView: Feed(library: library).pointerControls().frame(width: frame.width, height: frame.height))
            host.sizingOptions = []
            root = host
        }
        window.contentView = root
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(450))
        var previous: NSScrollView?
        var target: String?
        var offset: CGFloat = 0
        for pass in 1...4 {
            guard root.hitTest(.init(x: 450, y: 240))?.enclosingScrollView is VideoScrollView else {
                throw ClientError("切出动态后未命中书签网格")
            }
            // A keyboard shortcut or immediate click has no hover interval.
            if !CommandLine.arguments.contains("--no-hover"), pass == 1 || pass == 3 {
                library.prepareFollowing()
                try await Task.sleep(for: .milliseconds(180))
            }
            let start = CACurrentMediaTime()
            library.select(.subscriptions)
            let selected = CACurrentMediaTime()
            var displayed: NSScrollView?
            while CACurrentMediaTime() - start < 2 {
                root.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                if library.following?.items.count == 40,
                   let view = root.hitTest(.init(x: 450, y: 240))?.enclosingScrollView,
                   !(view is VideoScrollView), (view.documentView?.bounds.height ?? 0) > 2000 {
                    displayed = view
                    break
                }
                try await Task.sleep(for: .milliseconds(1))
            }
            guard let displayed else { throw ClientError("未显示关注动态") }
            let ready = CACurrentMediaTime()
            print("switch", pass, "select ms", (selected-start)*1000, "first content layout ms", (ready-start)*1000,
                  "reused scroll", displayed === previous, "y", displayed.contentView.bounds.minY)
            try await Task.sleep(for: .milliseconds(350))
            if toolbar && pass <= 2 { try await checkToolbar(window, root, displayed, first: pass == 1) }
            guard let posts = library.following, posts.items.count == 40, posts.error == nil,
                  SwitchFeedFixture.lock.withLock({ SwitchFeedFixture.reads }) == pass else {
                throw ClientError("关注动态未增量更新或重复请求")
            }
            if pass == 1 {
                displayed.contentView.scroll(to: .init(x: 0, y: 2560))
                displayed.reflectScrolledClipView(displayed.contentView)
                try await Task.sleep(for: .milliseconds(220))
                target = posts.visiblePost
                offset = displayed.contentView.bounds.minY
            } else if previous === displayed, abs(displayed.contentView.bounds.minY - offset) > 0.5 {
                throw ClientError("复用动态列表时行内偏移发生改变")
            }
            print("anchor", posts.visiblePost ?? "nil", "settled y", displayed.contentView.bounds.minY)
            guard target != nil, posts.visiblePost == target, displayed.contentView.bounds.minY > 1300 else {
                throw ClientError("再次切换时未恢复原动态")
            }
            previous = displayed
            library.select(.saved)
            try await Task.sleep(for: .milliseconds(220))
        }
        library.account = nil
        print("PASS switch, hit target, incremental reads and scroll restoration")
    }

    private static func checkToolbar(_ window: NSWindow, _ root: NSView, _ list: NSScrollView, first: Bool) async throws {
        func material(_ view: NSView) -> FeedToolbarMaterial.Backdrop? {
            if let match = view as? FeedToolbarMaterial.Backdrop { return match }
            for child in view.subviews {
                if let match = material(child) { return match }
            }
            return nil
        }
        guard let blur = material(root) else { throw ClientError("动态顶栏渐变未挂载") }
        let top = root.bounds.height - window.contentLayoutRect.maxY
        let y = list.contentView.bounds.minY
        let inset = list.contentInsets.top
        let offset = root.bounds.height - list.convert(list.bounds, to: nil).maxY
        let frame = blur.convert(blur.bounds, to: nil)
        let gap = root.bounds.height - frame.maxY
        print("toolbar", top, "list top", offset, "inset", inset, "y", y, "blur top", gap, "height", frame.height,
              "visible", blur.visibleRect.height, "opacity", blur.alphaValue)
        if let folder = ProcessInfo.processInfo.environment["PILI_NAV_SNAPSHOTS"] {
            let capture = Process()
            capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            let name = first ? "/timeline-first.png" : "/timeline-return.png"
            capture.arguments = ["-x", "-o", "-l\(window.windowNumber)", folder + name]
            try capture.run()
            while capture.isRunning { try await Task.sleep(for: .milliseconds(20)) }
            if capture.terminationStatus != 0 { throw ClientError("动态窗口截图失败") }
        }
        guard abs(offset) < 1, top > 0, inset > top, abs(gap) < 1, abs(frame.height - inset - 48) < 1,
              blur.visibleRect.height + 1 >= frame.height else { throw ClientError("工具栏或渐变覆盖范围错误") }
        if first {
            guard abs(y + inset) < 1, blur.alphaValue < 0.1 else { throw ClientError("动态首行被遮挡") }
        } else if blur.alphaValue < 0.95 { throw ClientError("动态切回时顶栏渐变未恢复") }
    }
}
