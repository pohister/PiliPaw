import AppKit
import SwiftUI

private final class DiscussionFixture: URLProtocol {
    static let lock = NSLock()
    private static var reads = [Int]()
    static var threadPages: [Int] { lock.withLock { reads } }
    static func photos(_ id: String, full: Bool) -> [Object] {
        (1...(id == "142" ? 5 : 1)).map { index in
            var pic: Object = ["url": "https://i0.hdslb.com/test/\(id)-\(index).png"]
            if id != "148" && !(id == "143" && full) {
                pic["width"] = 960
                pic["height"] = id == "146" ? 3840 : 480
            }
            return pic
        }
    }
    private static func illustrated(_ id: String) -> Object {
        let summary: Object = ["summary": ["text": "动态摘要"], "pics": photos(id, full: false)]
        let item: Object = ["major": ["opus": summary]]
        var post: Object = ["id_str": id, "basic": ["comment_type": 17, "comment_id_str": id]]
        if id == "144" {
            post["modules"] = ["module_author": ["name": "作者"], "module_dynamic": ["desc": ["text": "转发附言"]]]
            post["orig"] = illustrated("145")
        } else {
            post["modules"] = ["module_author": ["name": "作者"], "module_dynamic": item]
        }
        return post
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        let data: Object
        let key = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "id" }?.value ?? ""
        if url.host == "i0.hdslb.com" && url.path.hasPrefix("/test/") {
            let height = url.lastPathComponent.hasPrefix("146-") ? 3840 : 480
            let context = CGContext(data: nil, width: 960, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.setFillColor(red: 0.02, green: 0.68, blue: 0.91, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 960, height: height))
            let bytes = NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
            Thread.sleep(forTimeInterval: 0.09)
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200,
                httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: bytes)
            client?.urlProtocolDidFinishLoading(self)
            return
        } else if url.path.hasSuffix("/web-dynamic/v1/detail"), (141...148).contains(Int(key) ?? 0) {
            data = ["item": Self.illustrated(key)]
        } else if url.path.hasSuffix("/web-dynamic/v1/detail") {
            let id = key
            let body = String(repeating: "这是动态正文，用于检查打开评论后的位置。\n", count: id == "135" ? 92 : 1)
            var content: Object = ["desc": ["text": body]]
            if id == "139" { content["major"] = ["opus": ["summary": ["text": body]]] }
            let post: Object = ["id_str": id, "basic": ["comment_type": id == "140" ? 0 : 17, "comment_id_str": id],
                                "modules": ["module_author": ["name": "作者"], "module_dynamic": content]]
            data = ["item": post]
        } else if url.path.hasSuffix("/web-interface/nav") {
            let key = "https://fixture.invalid/" + String(repeating: "a", count: 32) + ".png"
            data = ["wbi_img": ["img_url": key, "sub_url": key]]
        } else if url.path.hasSuffix("/opus/detail") {
            Thread.sleep(forTimeInterval: 0.33)
            let paragraph: Object = ["text": ["nodes": [["word": ["words": "第二次请求返回的完整图文内容。"]]]]]
            if key == "147" {
                client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
                return
            }
            var parts = [paragraph]
            if key == "139" { parts = Array(repeating: paragraph, count: 42) }
            else { parts.append(["pic": ["pics": Self.photos(key, full: true)]]) }
            data = ["item": ["id_str": key, "basic": ["comment_type": 17, "comment_id_str": key],
                             "modules": [["module_content": ["paragraphs": parts]]]]]
        } else if url.path.hasPrefix("/x/v2/reply") {
            let fields = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
            func field(_ name: String) -> Int { Int(fields.first { $0.name == name }!.value!)! }
            let root = field("root"), page = field("pn")
            if field("oid") == 138 {
                client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
                return
            }
            let count = [136: 1, 137: 0][field("oid")] ?? [1: 42, 10: 86, 20: 125][root] ?? 20
            var cursor = ["num": page, "size": 20, "count": count]
            let ids: [Int]
            if root == 1 {
                // Short page, repeated page, then the missing parent of reply 4.
                ids = [[2, 4], [2], [3, 4]][page - 1]
                if page == 2 { cursor.removeValue(forKey: "num") }
            } else {
                if root == 10 { Self.lock.withLock { Self.reads.append(page) } }
                ids = ((page - 1) * 20..<min(page * 20, count)).map { 100 + $0 }
            }
            let rows: [Object] = ids.map { id in
                // The first four items of page four belong near the very top.
                let parent: Int
                switch root {
                case 1: parent = id - 1
                case 10 where (160...163).contains(id): parent = 100
                case 20 where id == 220: parent = 21
                default: parent = root
                }
                let message = root == 10 && id == 100 ? "0:14 片段" : "第 \(id) 条回复"
                return ["rpid": id, "root": root, "parent": parent,
                        "member": ["uname": "读者\(id)"], "content": ["message": message]]
            }
            Thread.sleep(forTimeInterval: root == 0 || page == 4 ? 0.14 : 0.04)
            data = ["page": cursor, "replies": rows]
        } else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        let bytes = try! JSONSerialization.data(withJSONObject: ["code": 0, "data": data])
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                             headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: bytes)
        client?.urlProtocolDidFinishLoading(self)
    }
}

extension PagingCheck {
    // Measure the main run loop including the scheduled 8 ms wait. These
    // intervals are independent of network latency and are not frame times.
    static func measureThread() async throws {
        let library = Library()
        var root = Comment(id: 1, author: "首层", avatar: "", vip: false, text: "回复测试", likes: 12, replies: 240)
        root.previewPage = 12
        root.preview = (2...241).map { n in
            Comment(id: n, author: "回复者 \(n)", avatar: "", vip: false,
                    text: String(repeating: "第 \(n) 行评论正文，滚动时会看到后续的回复。", count: n % 7 + 1),
                    likes: n, authorID: 321, root: 1, parent: n % 4 > 1 && n > 2 ? n - 1 : 1)
        }
        let start = CACurrentMediaTime()
        let rect = CGRect(x: 270, y: 126, width: 735, height: 610)
        let panel = NSWindow(contentRect: rect, styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        defer { panel.orderOut(nil) }
        let host = NSHostingView(rootView: ContentReplies(library: library, type: 1, oid: 99, parent: root) { EmptyView() })
        host.sizingOptions = []
        panel.contentView = host
        panel.setContentSize(rect.size)
        panel.title = "回复滚动测试"
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        host.layoutSubtreeIfNeeded()
        await Task.yield()
        print("create ms", (CACurrentMediaTime() - start) * 1000)
        try await Task.sleep(for: .milliseconds(510))
        func views(_ parent: NSView) -> [NSView] { [parent] + parent.subviews.flatMap(views) }
        guard let scroll = views(host).compactMap({ $0 as? NSScrollView }).max(by: { $0.frame.height < $1.frame.height }),
              let document = scroll.documentView else { throw ClientError("缺少评论滚动区") }
        let clip = scroll.contentView
        print("initial", document.frame, "views", views(host).count)
        for step in [52, 104] {
            var ticks = [Double]()
            var previous = CACurrentMediaTime()
            var drift: CGFloat = 0
            for _ in 0..<135 {
                let y = clip.bounds.minY + CGFloat(step)
                clip.scroll(to: CGPoint(x: 0, y: y))
                scroll.reflectScrolledClipView(clip)
                try await Task.sleep(for: .milliseconds(8))
                let now = CACurrentMediaTime()
                ticks.append((now - previous) * 1000)
                previous = now
                drift = max(drift, abs(clip.bounds.minY - y))
            }
            let sorted = ticks.sorted()
            print("step", step, "y", Int(clip.bounds.minY), "tick median / p95 / max", sorted[sorted.count / 2],
                  sorted[sorted.count * 95 / 100], sorted.last!, "over 20ms", ticks.filter { $0 > 20 }.count,
                  "max shift pt", drift, "views", views(host).count)
            try check(drift < 1, "回复滚动时位置跳变")
        }
    }

    static func publicThread(_ oid: Int) async throws {
        let api = BiliService()
        let library = Library(api: api)
        let rows = try await api.comments(oid, page: 1)
        guard let parent = rows.filter({ (21...200).contains($0.replies) }).max(by: { $0.replies < $1.replies }) else {
            throw ClientError("当前视频没有可用于跨页检查的公开回复")
        }
        let state = SheetState(parent: parent, api: api)
        var totals = [Int]()
        while state.more && state.page < 10 {
            try await state.fetchComments(oid, in: library, parent: parent)
            totals.append(state.comments.count)
        }
        let outline = state.displayedComments(parent: parent).threadedReplies()
        print("public reply count", parent.replies, "unique by page", totals, "renderable", outline.count)
        try check(!state.more && outline.count == Set(state.comments.map(\.id)).count && outline.count == parent.replies,
                  "公开回复数与分支汇总不一致，请核对接口的可见范围或新评论")
    }

    static func discussionWindows() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DiscussionFixture.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let api = BiliService(session: session)
        let library = Library(api: api)
        if CommandLine.arguments.contains("--picture-opening") {
            ImageStore.fixture = DiscussionFixture.self
            try await pictureOpening(library)
            return
        }
        if CommandLine.arguments.contains("--opening") {
            try await discussionOpening(library)
            return
        }
        let state = SheetState(api: api)
        let root = Comment.parse(["rpid": 1, "rcount": 42])
        for page in 1...3 {
            try await state.fetchComments(45, in: library, parent: root)
            try check(state.page == page && state.more == (page < 3), "短页或重复页提前中止分页")
        }
        let outline = state.displayedComments(parent: root).threadedReplies()
        try check(outline.map(\.id) == [2, 3, 4] && outline.map(\.depth) == [1, 2, 3], "缺少跨页父级或重复回复")
        print("PASS short and duplicate pages, server count, late parent and deduplication")

        let branch = Comment.parse(["rpid": 21, "root": 20, "parent": 20])
        let sparse = SheetState(parent: branch, api: api)
        for page in [3, 6] {
            try await sparse.fetchComments(48, in: library, parent: branch)
            try check(sparse.page == page && sparse.more && sparse.displayedComments(parent: branch).isEmpty,
                      "没有保留跨页分支的后续入口")
        }
        try await sparse.fetchComments(48, in: library, parent: branch)
        try check(sparse.page == 7 && !sparse.more && sparse.displayedComments(parent: branch).map(\.id) == [220],
                  "连续多页其他分支之后的回复丢失")
        print("PASS six sibling-only pages, retained cursor and selected branch on page seven")

        func wait(_ reason: String, _ ready: () -> Bool) async throws {
            let start = CACurrentMediaTime()
            while !ready() {
                if CACurrentMediaTime() - start > 4 { throw ClientError(reason) }
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        func move(_ scroll: NSScrollView, remaining: CGFloat) {
            let clip = scroll.contentView
            let maxY = scroll.documentView!.frame.height - clip.bounds.height
            clip.scroll(to: NSPoint(x: 0, y: max(0, maxY - remaining)))
            scroll.reflectScrolledClipView(clip)
        }
        func headers(_ view: NSView) -> [CommentHeader] {
            if view.isHidden { return [] }
            if let header = view as? CommentHeader { return [header] }
            return view.subviews.flatMap(headers)
        }
        let parent = Comment.parse(["rpid": 10, "rcount": 86, "content": ["message": String(repeating: "原评论\n", count: 67)]])
        let player = Playback()
        player.detail = Detail(video: player.video, aid: 48, summary: "", parts: [], avatar: "", counts: .init())
        player.clock.duration = 90
        let thread = host(ContentReplies(library: library, type: 1, oid: 48, parent: parent, player: player) { EmptyView() })
        player.window = thread
        defer { thread.orderOut(nil) }
        try await wait("未在滚动前读取前三页") { DiscussionFixture.threadPages.count >= 3 }
        try await Task.sleep(for: .milliseconds(200))
        try check(DiscussionFixture.threadPages == [1, 2, 3], "未限制初始请求")
        guard let list = find(thread.contentView!) else { throw ClientError("没有回复列表") }
        let key = String(UnicodeScalar(0xF701)!)
        let down = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.option, .function],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: thread.windowNumber, context: nil,
            characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: 125)!
        try check(SocialInput.handle(down, in: thread), "长原文挡住了回复快捷键")
        try await wait("长原文后无法定位首条回复") {
            let clip = list.contentView
            return headers(list).contains {
                $0.author.title == "读者100" && abs($0.convert($0.bounds, to: clip).minY - clip.bounds.minY) < 2
            }
        }
        print("PASS Option-Down enters the first reply below a long original")
        guard let row = headers(list).first(where: { $0.author.title == "读者100" })?.superview,
              let timed = row.subviews.compactMap({ $0 as? PlainComment.TextButton }).first
        else { throw ClientError("缺少时间戳所在楼层") }
        player.ready = true
        try await wait("视频就绪后时间跳转未恢复") { timed.accessibilityCustomActions()?.isEmpty == false }
        player.ready = false
        try await wait("视频未就绪时仍有时间跳转") { timed.accessibilityCustomActions()?.isEmpty != false }
        print("PASS thread timestamps follow player readiness")
        move(list, remaining: list.contentSize.height * 1.5)
        try await wait("未在抵达底部前加载后续回复") { DiscussionFixture.threadPages.contains(4) }
        func positions() -> [String: CGFloat] {
            let clip = list.contentView
            return Dictionary(uniqueKeysWithValues: headers(list).map {
                ($0.author.title, $0.convert($0.bounds, to: clip).minY - clip.bounds.minY)
            })
        }
        guard let current = positions().first(where: { (30...300).contains($0.value) }) else {
            throw ClientError("未找到阅读位置")
        }
        try await Task.sleep(for: .milliseconds(300))
        guard let y = positions()[current.key], abs(y - current.value) < 1 else {
            throw ClientError("上方分支插入回复导致阅读位置跳变 \(current), \(positions())")
        }
        print("PASS 4 earlier insertions, reading position drift", y - current.value)
        move(list, remaining: list.contentSize.height)
        try await wait("未能加载最后一页") { DiscussionFixture.threadPages.contains(5) }
        try await Task.sleep(for: .milliseconds(150))
        try check(DiscussionFixture.threadPages == [1, 2, 3, 4, 5], "回复请求遗漏或重复")
        move(list, remaining: 0)
        try await wait("没有渲染最后一条回复") { positions()["读者185"].map { (0..<list.contentSize.height).contains($0) } == true }
        print("PASS bounded initial pages and early continuation while scrolling", DiscussionFixture.threadPages)
        thread.orderOut(nil)

        let detail = host(DynamicView(library: library, mid: nil, initialID: "135", startAtComments: true))
        defer { detail.orderOut(nil) }
        let view = detail.contentView!
        func first() -> CommentHeader? { headers(view).first { $0.author.title == "读者100" } }
        try await wait("延迟加载后没有显示动态首条评论") { first()?.visibleRect.isEmpty == false }
        try await Task.sleep(for: .milliseconds(160))
        guard let header = first(), let scroll = header.enclosingScrollView else { throw ClientError("动态未定位到评论区") }
        let clip = scroll.contentView
        let landed = header.convert(header.bounds, to: clip).minY - clip.bounds.minY
        try check(clip.bounds.minY > clip.bounds.height && (0...125).contains(landed), "评论定位错误 \(landed), offset \(clip.bounds.minY)")
        try check(SocialInput.handle(down, in: detail), "动态详情未接收评论快捷键")
        try await wait("快捷键没有定位第二条动态评论") {
            headers(view).contains {
                $0.author.title == "读者101" && abs($0.convert($0.bounds, to: clip).minY - clip.bounds.minY) < 2
            }
        }
        print("PASS Option-Down moves to the next dynamic comment from the initial target")
        move(scroll, remaining: .greatestFiniteMagnitude)
        try await Task.sleep(for: .milliseconds(100))
        library.commentVotes.send(CommentVote(type: 17, oid: 135, id: 100, like: true, on: true))
        try await Task.sleep(for: .milliseconds(140))
        try check(abs(clip.bounds.minY) < 2, "手动滚动后又被拉回评论区")
        print("PASS delayed dynamic comments, first row at \(landed) pt, scroll back and local vote")
    }
}

extension PagingCheck {
    private static func discussionOpening(_ library: Library) async throws {
        let owner = host(Color.white)
        owner.makeKeyAndOrderFront(nil)
        library.presentation.attach(owner, library: library)
        defer { library.presentation.closeAll(); owner.orderOut(nil) }
        let parent = Comment.parse(["rpid": 11, "rcount": 20, "member": ["uname":"楼主","mid":125],
            "content":["message":String(repeating:"楼主评论，第一帧应该与加载完成时一样宽。",count:6)]])
        func headers(_ v: NSView) -> [CommentHeader] {
            if let h = v as? CommentHeader { return [h] }
            return v.subviews.flatMap(headers)
        }
        let cases: [(String, Route)] = [
            ("thread", .replies(48, parent)), ("list", .repliesFor(1, 48, "评论")),
            ("long", .dynamicDetail("135", comments: true)),
            ("short", .dynamicDetail("136", comments: true)), ("empty", .dynamicDetail("137", comments: true)),
            ("offline", .dynamicDetail("138", comments: true)), ("article", .dynamicDetail("139", comments: true)),
            ("disabled", .dynamicDetail("140", comments: true)), ("post", .dynamicDetail("135"))
        ]
        for (name, route) in cases {
            // Simulate a click while the opener is still animating. Sampling
            // only after SwiftUI has mounted a header misses the initial resize.
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.3
                context.allowsImplicitAnimation = true
                withAnimation { library.show(route) }
            } completionHandler: {}
            guard let item = library.presentation.spaces.last,
                  let panel = library.presentation.panel(for: item.id), let root = panel.contentView
            else { throw ClientError("缺少评论窗口") }
            defer { library.presentation.close(item.id) }
            let initial = panel.frame
            let start = CACurrentMediaTime()
            var replyFrames = [CGRect]()
            var offsets = [CGFloat](), widths = [CGFloat](), positions = [CGFloat]()
            while CACurrentMediaTime() - start < (name == "article" ? 0.92 : 0.56) {
                try check(panel.frame == initial && root.bounds.size == panel.contentLayoutRect.size,
                          "\(name) 打开后窗口尺寸发生变化 \(initial) → \(panel.frame)")
                if let list = find(root), list.contentSize.height > 0, let doc = list.documentView, doc.frame.height > 0 {
                    let clip = list.contentView
                    if offsets.last != clip.bounds.minY { offsets.append(clip.bounds.minY) }
                    if name == "thread", let reply = panel.inputView(PlainComment.TextButton.self) {
                        let rect = reply.convert(reply.bounds, to: root)
                        if replyFrames.last != rect { replyFrames.append(rect) }
                    }
                    if let h = headers(root).first(where: { $0.author.title == (name == "thread" ? "楼主" : "读者100") }) {
                        let y = h.convert(h.bounds, to: clip).minY - clip.bounds.minY
                        if widths.last != h.bounds.width { widths.append(h.bounds.width) }
                        if positions.last != y { positions.append(y) }
                    }
                }
                try await Task.sleep(for: .milliseconds(6))
            }
            print(name, "offsets", offsets, "header widths", widths, "row positions", positions)
            if name == "thread" {
                print("thread window", initial.size, "first reply", replyFrames)
                try check(replyFrames.count == 1 && replyFrames[0].width > root.bounds.width - 110,
                          "首条回复正文缩放或偏移")
            }
            let startAtTop = ["thread", "list", "disabled", "post"].contains(name)
            try check(!offsets.isEmpty && offsets.allSatisfy { startAtTop ? abs($0) < 1 : $0 > 80 },
                      "\(name) 首次显示了错误的内容")
            if name == "article" { try check(offsets.last! > 800, "完整图文没有载入") }
            if ["thread", "list", "long", "short", "article"].contains(name) {
                try check(widths.count == 1 && abs(widths[0] - root.bounds.width + 32) < 1, "\(name) 评论宽度发生变化")
                try check(positions.count == 1 && (0...100).contains(positions[0]), "\(name) 首行评论发生跳动")
            }
            if let path = ProcessInfo.processInfo.environment["PILI_OPENING_SNAPSHOTS"] {
                let shot = Process()
                shot.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                shot.arguments = ["-x", "-o", "-l\(panel.windowNumber)", path + "/" + name + ".png"]
                try shot.run()
                while shot.isRunning { try await Task.sleep(for: .milliseconds(10)) }
                try check(shot.terminationStatus == 0, "截图失败 \(name)")
            }
        }
        print("PASS initial discussion size and location across delayed, short, empty, offline, full article and post openings")
    }
}

extension PagingCheck {
    private static func pictureOpening(_ library: Library) async throws {
        let owner = host(Color.white)
        owner.makeKeyAndOrderFront(nil)
        library.presentation.attach(owner, library: library)
        defer { library.presentation.closeAll(); owner.orderOut(nil) }
        var failures = [String]()
        for (id, comments) in [("141", false), ("142", false), ("143", false), ("144", false), ("148", false),
                               ("147", false), ("141", true), ("142", true), ("146", true), ("144", true)] {
            let name = id + (comments ? "-comments" : "-body")
            // Feed thumbnails are often already in memory when a detail is opened.
            if CommandLine.arguments.contains("--warm") {
                let pics = DiscussionFixture.photos(id == "144" ? "145" : id, full: false)
                for pic in pics {
                    let wide = pic.int("width") > 0 && pic.int("height") < 1000
                    _ = try await ImageStore.shared.loadAsset(pic.text("url"), width: wide && pics.count == 1 ? 960 : 400,
                                                              use: wide ? .picture : .album)
                }
            }
            library.show(.dynamicDetail(id, comments: comments))
            guard let item = library.presentation.spaces.last, let panel = library.presentation.panel(for: item.id),
                  let root = panel.contentView else { throw ClientError("无法打开图文动态") }
            defer { library.presentation.close(item.id) }
            var sizes = [CGFloat](), offsets = [CGFloat](), positions = [CGFloat]()
            let start = CACurrentMediaTime()
            while CACurrentMediaTime() - start < 1.05 {
                if let album = panel.inputView(TimelineAlbum.Album.self), let tile = album.subviews.first,
                   tile.bounds.width > 0, sizes.last != tile.bounds.width { sizes.append(tile.bounds.width) }
                if let scroll = find(root), scroll.contentSize.height > 0 {
                    let clip = scroll.contentView
                    if offsets.last != clip.bounds.minY { offsets.append(clip.bounds.minY) }
                    if let header = panel.inputView(CommentHeader.self, where: { $0.author.title == "读者100" }) {
                        let y = header.convert(header.bounds, to: clip).minY - clip.bounds.minY
                        if positions.last != y { positions.append(y) }
                    }
                }
                try await Task.sleep(for: .milliseconds(7))
            }
            print(name, "mounted album widths", sizes, "offsets", offsets, "first comment y", positions)
            if comments {
                if positions.count != 1 || abs(positions[0] - 45) > 1 || offsets.count != 1 || offsets[0] < 100 {
                    failures.append(name)
                }
            } else {
                let expected: [CGFloat] = id == "142" ? [164] : id == "147" ? [525] : []
                if sizes != expected || positions.count > 1 || offsets != [0] { failures.append(name) }
                if expected.isEmpty {
                    let photoID = id == "144" ? "145" : id
                    let url = DiscussionFixture.photos(photoID, full: true)[0].text("url")
                    try check(ImageStore.shared.cachedAsset(url, width: 1200, use: .picture) != nil,
                              "详情未加载完整配图 \(name)")
                }
            }
        }
        for cached in [true, false] {
            let url = "https://i0.hdslb.com/test/reply-\(cached).png"
            if cached { _ = try await ImageStore.shared.loadAsset(url, width: 1152) }
            let reply = Comment(id: 101, author: "读者", avatar: "", vip: false, text: "带配图的评论", likes: 0,
                                pictures: [.init(url: url)])
            library.show(.replies(141, reply, type: 17))
            guard let item = library.presentation.spaces.last, let panel = library.presentation.panel(for: item.id)
            else { throw ClientError("无法打开带图评论") }
            defer { library.presentation.close(item.id) }
            var widths = [CGFloat]()
            let start = CACurrentMediaTime()
            while CACurrentMediaTime() - start < 0.5 {
                if let photo = panel.inputView(CommentPhoto.self), photo.bounds.width > 0,
                   (cached || photo.displayedBitmap != nil), widths.last != photo.bounds.width { widths.append(photo.bounds.width) }
                try await Task.sleep(for: .milliseconds(2))
            }
            print("reply without dimensions, cached", cached, "widths", widths)
            if widths != [525] { failures.append("reply") }
        }
        try check(failures.isEmpty, "图文动态首次打开发生重排或定位错误 \(failures)")
        print("PASS illustrated posts, galleries, reposts, omitted dimensions, article failure and comment entry")
    }
}
