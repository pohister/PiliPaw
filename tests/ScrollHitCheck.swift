import AppKit
import SwiftUI

private final class HomeCoverFixture: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "covers.invalid" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        let bytes = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200,
            httpVersion: nil, headerFields: ["Content-Type":"image/png"])!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: bytes)
        client?.urlProtocolDidFinishLoading(self)
    }
}

// ./build.sh paging --scroll-hit [--filter-wheel]
extension PagingCheck {
    static func socialSwipe(_ window: NSWindow, point: NSPoint, dx: Int32, dy: Int32 = 0) async throws {
        func locate(_ view: NSView) -> SocialTabSwipe.Region? {
            if let region = view as? SocialTabSwipe.Region { return region }
            for child in view.subviews {
                if let found = locate(child) { return found }
            }
            return nil
        }
        guard let region = locate(window.contentView!) else { throw ClientError("缺少内容横滑识别区域") }
        for phase in [NSEvent.Phase.began, .changed, .ended, .ended] {
            region.observe(FixtureWheel(window, at: point, dx: phase == .began ? dx : 0,
                                       dy: phase == .began ? dy : 0, phase: phase))
        }
        region.observe(FixtureWheel(window, at: point, dx: dx, dy: dy, momentum: .changed))
        try await Task.sleep(for: .milliseconds(220))
    }

    private static func socialInputs() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PagingFixture.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let library = Library(api: BiliService(session: session))
        library.account = Profile(name: "测试", avatar: "", mid: 42)
        library.select(.subscriptions)
        let feed = host(Feed(library: library))
        defer { feed.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(400))
        guard let posts = library.following else { throw ClientError("动态列表未就绪") }
        let point = NSPoint(x: 550, y: 350)
        try await socialSwipe(feed, point: .init(x: 420, y: 675), dx: -80)
        try await socialSwipe(feed, point: .init(x: 15, y: 350), dx: -80)
        try await socialSwipe(feed, point: point, dx: -5, dy: -80)
        try await socialSwipe(feed, point: point, dx: -14)
        try check(posts.tab == "all" && PagingFixture.followRequests == 1, "边缘、纵向或短滑误触")
        for (index, tab) in ["video", "article", "pgc", "article"].enumerated() {
            try await socialSwipe(feed, point: point, dx: index == 3 ? 110 : -110)
            try check(posts.tab == tab && PagingFixture.followRequests == index + 2, "动态横滑到 \(tab) 错误或重复")
        }
        print("PASS feed horizontal switching, edge and vertical isolation, momentum and repeated end")

        // A local counter replaces any network action, including on Cmd-Return.
        var submits = 0
        let form = host(TextEditor(text: .constant("测试")).background { SocialInput(send: { submits += 1 }) })
        defer { form.orderOut(nil) }
        form.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(250))
        guard let editor = find(form.contentView!)?.documentView as? NSTextView else { throw ClientError("没有编辑器") }
        form.makeFirstResponder(editor)
        func submit(repeated: Bool) -> Bool {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: form.windowNumber, context: nil,
                characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: repeated, keyCode: 36)!
            return SocialInput.handle(event, in: form)
        }
        try check(submit(repeated: false) && submit(repeated: true) && submits == 1, "发送快捷键未生效或重复发送")
        editor.setMarkedText("输入法", selectedRange: NSRange(location: 0, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        try check(editor.hasMarkedText() && !submit(repeated: false) && submits == 1, "输入法候选期间误发送")
        print("PASS Command-Return focus, repeat and marked text guard")
        try await commentScroll()
    }

    // Test actual SwiftUI comment rows and the AppKit wheel path in an
    // isolated window. No login, network, disk cache or system input.
    private static func commentScroll() async throws {
        let library = Library()
        let player = library.player
        loadScrollComments(player)
        let window = host(WatchView(library: library, player: player).pointerControls())
        defer { window.orderOut(nil) }
        window.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(500))
        let point = NSPoint(x: 866, y: 420)
        guard let scroll = window.contentView?.hitTest(point)?.enclosingScrollView else { throw ClientError("未找到评论区") }
        if CommandLine.arguments.contains("--comment-reuse") {
            func find(_ view: NSView) -> CommentColumn.Surface? {
                if let column = view as? CommentColumn.Surface { return column }
                for child in view.subviews { if let found = find(child) { return found } }
                return nil
            }
            guard let surface = find(scroll) else { throw ClientError("未加载原生评论列") }
            func names() -> [String] {
                let rows = surface.subviews.compactMap { $0 as? PlainComment.Row }
                return rows.filter { !$0.isHidden && !$0.visibleRect.isEmpty }
                    .sorted { $0.frame.minY < $1.frame.minY }
                    .flatMap { $0.subviews.compactMap { ($0 as? CommentHeader)?.author.title } }
                    .filter { $0.hasPrefix("评论用户") }
            }
            func move(_ y: CGFloat) async throws {
                scroll.contentView.scroll(to: CGPoint(x: 0, y: y))
                scroll.reflectScrolledClipView(scroll.contentView)
                try await Task.sleep(for: .milliseconds(120))
            }
            try check(names().first == "评论用户 1", "首屏为空")
            for i in 1...12 { try await move(CGFloat(1300 * i)) }
            let before = names()
            try check(!before.isEmpty && !before.contains("评论用户 1") && surface.subviews.count < 30,
                      "评论列没有复用或显示了旧行")
            let oldHeight = surface.bounds.height
            player.comments.append(Comment(id: 181, author: "评论用户 181", avatar: "", vip: false,
                                           text: "续页", likes: 0, authorID: 681))
            try await Task.sleep(for: .milliseconds(180))
            try check(names() == before && surface.bounds.height > oldHeight, "续页位置或高度错误")
            try await move(scroll.documentView!.bounds.height - scroll.contentView.bounds.height)
            try check(names().last == "评论用户 181", "最后一行不可见")
            try await move(0)
            window.setContentSize(NSSize(width: 918, height: 710))
            try await Task.sleep(for: .milliseconds(280))
            try check(names().first == "评论用户 1" && !surface.visibleRect.isEmpty, "改宽后丢失首行")
            print("PASS recycled rows, append without a jump, last row, return to top and resize")
            return
        }
        if CommandLine.arguments.contains("--social-input") {
            func jump(_ down: Bool) async throws -> CGFloat {
                let key = String(UnicodeScalar(down ? 0xF701 : 0xF700)!)
                let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.option, .function],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: down ? 125 : 126)!
                try check(SocialInput.handle(event, in: window), "没有可用的主评论快捷键")
                try await Task.sleep(for: .milliseconds(180))
                return scroll.contentView.bounds.minY
            }
            let a = try await jump(true), b = try await jump(true), c = try await jump(false)
            print("comment steps", a, b, c)
            try check(a > 0 && b > a && abs(a - c) < 2, "上下条评论定位不正确")
            print("PASS Option-Up/Down active comments")
            return
        }
        for direction: Int32 in [-1, 1] {
            let before = scroll.contentView.bounds.minY
            var samples = [Double]()
            for _ in 0..<150 {
                let start = CACurrentMediaTime()
                NSApp.sendEvent(FixtureWheel(window, at: point, dx: 0, dy: 96 * direction))
                try await Task.sleep(for: .microseconds(8333))
                samples.append((CACurrentMediaTime() - start) * 1000)
            }
            try await Task.sleep(for: .milliseconds(250))
            let moved = (before - scroll.contentView.bounds.minY) * CGFloat(direction)
            try check(moved > 12000 && player.panel == .comments, "滚动不足或误切换 \(moved) 点")
            samples.sort()
            print("comments", direction < 0 ? "down" : "back", "points", Int(moved),
                  String(format: "main interval ms p50 %.1f p95 %.1f p99 %.1f max %.1f", samples[75], samples[142], samples[148], samples[149]),
                  "over 16.7 ms", samples.filter { $0 > 16.7 }.count)
        }
    }

    static func scrollHit() async throws {
        if CommandLine.arguments.contains("--headers") {
            try await feedHeaders()
            return
        }
        if CommandLine.arguments.contains("--social-input") {
            try await socialInputs()
            return
        }
        if CommandLine.arguments.contains("--pull-home") {
            try await pullHome()
            return
        }
        if CommandLine.arguments.contains("--pull-panels") {
            try await pullPanels()
            return
        }
        if CommandLine.arguments.contains("--pull") {
            try await pullToRefresh()
            return
        }
        if CommandLine.arguments.contains("--episodes") {
            try await episodeCards()
            return
        }
        if CommandLine.arguments.contains("--comment-scroll") || CommandLine.arguments.contains("--comment-reuse") {
            try await commentScroll()
            return
        }
        if CommandLine.arguments.contains("--player-sidebar") {
            try await playerSidebar()
            return
        }
        if CommandLine.arguments.contains("--inline-wheel") {
            try await inlineWheel()
            return
        }
        let library = Library()
        library.items = (0..<128).map { Video(id: "fixture-\($0)", title: "视频 \($0)") }
        for section in [SectionID.home, .ranking] {
            library.section = section
            library.scrollTarget = nil
            try await checkWheel(section, Feed(library: library))
        }

        let model = PostModel()
        for index in 1...35 {
            let images = (0..<(index.isMultiple(of: 2) ? 7 : 1)).map { ["url": "fixture:\($0)"] }
            let major: Object = ["opus": ["title": String(repeating: "说明文字", count: index % 5 + 1), "pics": images]]
            let modules: Object = ["module_author": ["name": "号\(index)"], "module_dynamic": ["major": major]]
            model.items.append(Post(["modules": modules, "id_str": String(index)])!)
        }
        library.section = .subscriptions
        try await checkWheel(.subscriptions, DynamicView(library: library, mid: nil, following: model))
    }

    // ./build.sh paging --scroll-hit --headers -AppleShowScrollBars Always
    private static func feedHeaders() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PagingFixture.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let api = BiliService(session: session)
        let library = Library(api: api)
        library.query = "测试"
        let posts = PostModel(api: api)
        posts.creators.items = (1...24).map { CommunityRow(id: "\($0)", title: "创作者\($0)", detail: "", mid: $0) }
        posts.creators.live = [posts.creators.items[1]]
        posts.creators.more = true
        let window = host(VStack(alignment: .leading, spacing: 0) {
            FeedControls(library: library).frame(width: 900, height: 64)
            FollowingCreators(library: library, model: posts, people: posts.creators, owner: 42)
                .padding(.horizontal, 16).frame(width: 900, height: 76)
            FeedControls(library: library).frame(width: 530, height: 64)
        }.frame(width: 1060, height: 740, alignment: .topLeading)
            .pointerControls().tint(.bili).environment(\.locale, Locale(identifier: "zh_CN")))
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(300))
        func click(_ x: CGFloat, _ top: CGFloat) async throws {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                NSApp.postEvent(NSEvent.mouseEvent(with: type, location: .init(x: x, y: 740 - top), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    eventNumber: 1, clickCount: 1, pressure: 1)!, atStart: false)
            }
            try await Task.sleep(for: .milliseconds(500))
        }
        guard let strip = find(window.contentView!) else { throw ClientError("找不到关注栏") }
        try check(!strip.hasHorizontalScroller && strip.contentSize.height >= 38, "滚动条遮挡头像")
        try await click(746, 102)
        try check(strip.contentView.bounds.minX >= strip.contentSize.width - 1, "无法翻到下一组关注")
        try await click(95, 102)
        try check(abs(strip.contentView.bounds.minX) < 2, "无法返回第一组关注")
        try await click(130, 102)
        try check(posts.selectedCreator?.mid == 2, "直播中头像未选中对应作者")
        try await click(130, 102)
        try check(posts.selectedCreator == nil, "无法取消作者筛选")
        NSApp.sendEvent(FixtureWheel(window, at: .init(x: 360, y: 638), dx: -160, dy: 0))
        try await Task.sleep(for: .milliseconds(300))
        try check(strip.contentView.bounds.minX > 100, "关注横滑失效")
        strip.contentView.scroll(to: NSPoint(x: strip.documentView!.bounds.width - strip.contentSize.width, y: 0))
        strip.reflectScrolledClipView(strip.contentView)
        try await Task.sleep(for: .milliseconds(350))
        try check(posts.creators.items.last?.mid == 25 && !posts.creators.more, "最后一组关注没有加载下一页")
        posts.creators.term = "下一页"
        try await Task.sleep(for: .milliseconds(250))
        try check(abs(strip.contentView.bounds.minX) < 2, "搜索关注后列表没有回到开头")

        func choose(_ x: CGFloat, _ top: CGFloat, _ title: String, count: Int, expected: String) async throws {
            let observer = NotificationCenter.default.addObserver(
                forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main
            ) { note in
                guard let menu = note.object as? NSMenu else { return }
                let timer = Timer(timeInterval: 0.08, repeats: false) { _ in
                    let options = menu.items.filter { !$0.isHidden && $0.isEnabled && !$0.hasSubmenu }
                    menu.cancelTracking()
                    guard options.count == count, let item = options.first(where: { $0.title == title }) else { return }
                    menu.performActionForItem(at: menu.index(of: item))
                }
                RunLoop.main.add(timer, forMode: .common)
            }
            defer { NotificationCenter.default.removeObserver(observer) }
            try await click(x, top)
            try check(library.items.first?.title == "测试/" + expected + "/1", "菜单未直接展开或筛选请求错误 · \(title)")
        }
        try await choose(666, 32, "知识", count: 18, expected: "36/0/totalrank")
        try await choose(782, 32, "10 至 30 分钟", count: 5, expected: "36/2/totalrank")
        try await click(126, 32)
        try check(library.items.first?.title == "测试/36/2/click/1", "排序清空了分区或时长")
        try await choose(65, 172, "最新发布", count: 4, expected: "36/2/pubdate")
        try await choose(282, 172, "游戏", count: 18, expected: "4/2/pubdate")
        try await click(870, 32)
        try check(library.items.first?.title == "测试/0/0/totalrank/1", "重置没有同时清除所有条件")
        print("PASS full creator avatars, mouse paging, live creator filter, flat search menus, compact sort and reset")
    }

    private static func inlineWheel() async throws {
        let window = host(ScrollView {
            VStack(spacing: 0) {
                Color.clear.frame(height: 224)
                ScrollView(.horizontal) {
                    Color.gray.frame(width: 2200, height: 210)
                }.frame(height: 210).background { VerticalScrollRelay() }
                Color.clear.frame(height: 1600)
            }
        })
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(240))
        let point = NSPoint(x: 500, y: 410)
        guard let root = window.contentView, let outer = find(root),
              let inner = root.hitTest(point)?.enclosingScrollView, inner !== outer else {
            throw ClientError("未命中内嵌横排内容")
        }
        let x = inner.contentView.bounds.minX, y = outer.contentView.bounds.minY
        NSApp.sendEvent(FixtureWheel(window, at: point, dx: -56, dy: 0))
        try await Task.sleep(for: .milliseconds(80))
        try check(abs(inner.contentView.bounds.minX - x - 56) < 2 && outer.contentView.bounds.minY == y, "横向手势未保留")
        NSApp.sendEvent(FixtureWheel(window, at: point, dx: 0, dy: -56))
        try await Task.sleep(for: .milliseconds(80))
        try check(abs(outer.contentView.bounds.minY - y - 56) < 2 && abs(inner.contentView.bounds.minX - x - 56) < 2,
            "横排区域未把纵向手势交给页面")
        print("PASS inline horizontal strip and vertical parent moved independently at the same pointer location")
    }

    private static func checkWheel<V: View>(_ section: SectionID, _ view: V) async throws {
        let window = NSWindow(contentRect: NSRect(x: 20, y: 30, width: 1000, height: 660),
            styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.toolbar = NSToolbar(identifier: "Wheel")
        let root = NSHostingView(rootView: NavigationSplitView {
            Text("侧栏")
        } detail: {
            view.pointerControls().navigationTitle(section.rawValue).toolbar { Button("刷新") {} }
        })
        root.sizingOptions = []
        window.contentView = root
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(380))
        guard let scroll = find(root) else { throw ClientError("未找到滚动区域") }
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 300))
        scroll.reflectScrolledClipView(scroll.contentView)
        try await Task.sleep(for: .milliseconds(150))

        func probe(x: CGFloat, top: CGFloat, count: Int, dx: Int32 = 0, dy: Int32 = -48) async throws {
            let start = scroll.contentView.bounds.minY
            let point = NSPoint(x: x, y: root.bounds.height - top)
            for _ in 0..<count {
                NSApp.sendEvent(FixtureWheel(window, at: point, dx: dx, dy: dy))
                try await Task.sleep(for: .milliseconds(16))
            }
            try await Task.sleep(for: .milliseconds(50))
            let moved = scroll.contentView.bounds.minY - start
            let expected = -CGFloat(dy) * CGFloat(count)
            try check(abs(moved - expected) < 2,
                "\(section.rawValue) (\(x),\(top)) 预期向下 \(expected) pt，实际 \(moved) pt")
        }

        try await probe(x: 500, top: 330, count: 20)
        if section == .subscriptions && CommandLine.arguments.contains("--filter-wheel") {
            try await probe(x: 572, top: 72, count: 4)
            print("PASS following filter bar")
        }
        if section != .subscriptions {
            for x: CGFloat in [154, 433] { try await probe(x: x, top: 330, count: 4) }
            for depth: CGFloat in [2, 6, 10, 14, 16] {
                try await probe(x: 500, top: scroll.contentInsets.top + depth, count: 3)
            }
            if section == .ranking && CommandLine.arguments.contains("--filter-wheel") {
                try await probe(x: 572, top: 72, count: 4)
                print("PASS ranking filter menu")
            }
        }
        try await probe(x: 500, top: 330, count: 5, dx: -6, dy: -14)
        try await probe(x: 500, top: 330, count: 5, dx: -16, dy: -8)
        try await probe(x: 500, top: 330, count: 20)
        print("PASS", section.rawValue, "stationary pointer, two 20-event runs and diagonal scrolling")
    }
}

extension PagingCheck {
    private static func playerSidebar() async throws {
        NSApp.setActivationPolicy(.accessory)
        NSApp.activate(ignoringOtherApps: true)
        let library = Library()
        let player = library.player
        player.video = Video(id: "BV0000000001", title: "播放窗口", author: "播放页作者")
        player.video.mid = 123
        let parts = [1, 2].map { Part(id: $0, name: "分集 \($0)", duration: 60) }
        player.detail = Detail(video: player.video, aid: 3, summary: "视频简介", parts: parts,
                               avatar: "fixture:author", counts: .init(likes: 20, comments: 32))
        player.comments = (1...32).map {
            Comment(id: $0, author: "评论用户 \($0)", avatar: "", vip: false, text: "评论正文", likes: $0, authorID: 789)
        }
        player.comments[0] = Comment.parse(["rpid": 1, "mid": 789, "like": 1, "member": [
            "uname": "评论用户 1", "official_verify": ["type": 0], "is_senior_member": 1,
            "level_info": ["current_level": 6]], "content": ["message": "&#34;#FF7R系列# &#34;的蒂法"]])
        player.comments[0].replies = 12
        player.comments[0].action = 1
        player.comments[0].preview = [
            Comment(id: 101, author: "林间", avatar: "", vip: true, text: "日落前十分钟，站在桥上刚好能看见。", likes: 4, authorID: 654, root: 1, parent: 1),
            Comment(id: 102, author: "栗子", avatar: "", vip: false, text: "原来是在这里拍的！", likes: 2, authorID: 655, root: 1, parent: 1)
        ]
        player.comments[0].preview[1].byline.uploader = true
        player.comments[0].byline.uploader = true
        player.comments[1] = Comment(id: 2, author: "长评用户", avatar: "", vip: false,
                                     text: (1...8).map { "第 \($0) 行评论" }.joined(separator: "\n"), likes: 10, authorID: 790)
        player.comments[1].badges = MemberBadges(["official_verify": ["type": 1], "level": 4])
        player.comments[2] = Comment.parse(["rpid": 3, "mid": 789, "like": 3, "member": [
            "uname": "评论用户 3", "vip": ["vipStatus": 1], "level": 2], "content": ["message": "评论正文"]])
        player.moreComments = false
        player.related = (1...16).compactMap { i -> RelatedVideo? in
            var row: Object = ["bvid": "BV" + String(format: "%010d", i + 1), "title": "推荐视频第 \(i) 集，标题长时显示两行",
                "owner": ["mid": 456, "name": "推荐视频作者", "face": "fixture:author"], "pic": "fixture:cover",
                "duration": 75, "stat": ["view": 318256, "danmaku": 1456],
                "pubdate": 1710000000, "rights": ["is_cooperation": i % 2]]
            if i == 1 { row["rcmd_reason"] = "点赞飙升"; row["is_followed"] = 1 }
            return RelatedVideo(row)
        }
        let window = host(WatchView(library: library, player: player).pointerControls().background(Color.white).environment(\.colorScheme, .light))
        defer { library.presentation.closeAll(); window.orderOut(nil) }
        window.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(320))

        func capture(_ name: String, _ rect: NSRect = NSRect(x: 718, y: 0, width: 342, height: 560)) throws {
            guard let directory = ProcessInfo.processInfo.environment["PILI_SIDEBAR_SNAPSHOTS"] else { return }
            let root = window.contentView!
            let bitmap = root.bitmapImageRepForCachingDisplay(in: rect)!
            root.cacheDisplay(in: rect, to: bitmap)
            let path = URL(fileURLWithPath: directory).appendingPathComponent(name + ".png")
            try bitmap.representation(using: .png, properties: [:])!.write(to: path)
        }
        func wheel(_ dx: Int32, _ dy: Int32, _ phase: NSEvent.Phase, at x: CGFloat = 860,
                   y: CGFloat = 440, momentum: NSEvent.Phase = []) {
            NSApp.sendEvent(FixtureWheel(window, at: NSPoint(x: x, y: y), dx: dx, dy: dy, phase: phase, momentum: momentum))
        }
        func click(_ x: CGFloat, top: CGFloat) async throws {
            for space in library.presentation.spaces { library.presentation.close(space.id) }
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                NSApp.sendEvent(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: 740 - top), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!)
            }
            try await Task.sleep(for: .milliseconds(55))
        }
        func author(_ id: Int, _ x: CGFloat, _ top: CGFloat) async throws {
            try await click(x, top: top)
            guard library.presentation.spaces.count == 1, case .author(id)? = library.presentation.spaces.first?.route else {
                throw ClientError("头像或名称点击错误 \(x),\(top)")
            }
        }
        try check(player.panel == .related && player.related.count == 16, "推荐列表未就绪")
        if CommandLine.arguments.contains("--sidebar-timing") {
            // Observe layout while crossing the commit threshold, not just the
            // cheap four-point drag before the other page is brought in.
            for turn in 1...6 {
                let dx: Int32 = turn.isMultiple(of: 2) ? 1 : -1
                let point = NSPoint(x: 870, y: 420)
                guard let previous = window.contentView?.hitTest(point)?.enclosingScrollView else {
                    throw ClientError("切栏前未命中列表")
                }
                wheel(8 * dx, 0, .began)
                try await Task.sleep(for: .milliseconds(32))
                let x = previous.convert(previous.bounds, to: nil).minX
                let start = CACurrentMediaTime()
                var last = start
                var first: Double?
                var gap: Double = 0
                wheel(20 * dx, 0, .changed)
                wheel(0, 0, .ended)
                let expected: Panel = dx < 0 ? .comments : .related
                try check(player.panel == expected, "未切换到目标栏")
                repeat {
                    try await Task.sleep(for: .milliseconds(2))
                    let now = CACurrentMediaTime()
                    gap = max(gap, now - last)
                    last = now
                    if first == nil && (previous.window == nil || abs(previous.convert(previous.bounds, to: nil).minX - x) > 1) {
                        first = now - start
                    }
                } while last - start < 0.45
                guard let next = window.contentView?.hitTest(point)?.enclosingScrollView,
                      next !== previous, let first else { throw ClientError("切栏后未切换交互页面") }
                print("commit", turn, expected.rawValue,
                      String(format: "first layout %.1f ms, largest main task gap %.1f ms", first * 1000, gap * 1000))
            }
            return
        }

        try await author(123, 36, 480)
        try await author(123, 79, 480)
        player.detail?.creators = VideoCreator.team([
            "owner": ["mid":123, "name":"旅行日记"],
            "staff": [["mid":14, "name":"蓝色海岸", "title":"摄影"]]
        ])
        try await Task.sleep(for: .milliseconds(120))
        try await author(123, 36, 506)
        try await author(14, 213, 506)
        player.detail?.creators = []
        print("PASS team with omitted owner, member profiles")
        try await author(456, 865, 103)
        try await author(456, 886, 103)
        for (x, top): (CGFloat, CGFloat) in [(780, 95), (893, 66)] {
            try await click(x, top: top)
            guard library.presentation.spaces.count == 1,
                  case .playback(let item, _)? = library.presentation.spaces.first?.route, item.id == player.related[0].id
            else { throw ClientError("推荐封面或标题没有打开正确的视频") }
        }
        print("PASS player and recommended author avatars and names isolated from video title and cover")

        wheel(-60, 0, .began, at: 300)
        wheel(-35, 0, .changed)
        wheel(0, 0, .ended)
        try check(player.panel == .related, "视频区误切栏")
        wheel(-5, -17, .began)
        try await Task.sleep(for: .milliseconds(20))
        wheel(-80, -7, .changed)
        try await Task.sleep(for: .milliseconds(20))
        wheel(0, 0, .ended)
        try await Task.sleep(for: .milliseconds(160))
        try check(player.panel == .related, "纵向手势误切栏")
        guard let initial = window.contentView?.hitTest(NSPoint(x: 860, y: 440))?.enclosingScrollView else {
            throw ClientError("未找到切栏前的推荐列表")
        }
        func origin() -> CGFloat { initial.convert(initial.bounds, to: nil).minX }
        let home = origin()
        let top = NSRect(x: 718, y: 0, width: 342, height: 152)
        let began = CACurrentMediaTime()
        wheel(-4, 0, .began)
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            while origin() == home && CACurrentMediaTime() - began < 0.3 {
                try await Task.sleep(for: .milliseconds(2))
            }
            print("initial drag points", home - origin(), "layout ms", Int(1000 * (CACurrentMediaTime() - began)))
            try check(abs(home - origin() - 4) <= 1, "横向手势已识别，但首段内容没有跟随")
        }
        wheel(-15, 0, .changed)
        try await Task.sleep(for: .milliseconds(50))
        try capture("tracking", top)
        wheel(0, 0, .cancelled)
        try await Task.sleep(for: .milliseconds(175))
        try check(player.panel == .related && abs(origin() - home) < 1, "短手势误切栏或回弹未归位")
        let actionRect = NSRect(x: 0, y: 493, width: 695, height: 55)
        try capture("idle", actionRect)
        player.engagement = Engagement(liked: true, favorite: true, coins: 1)
        wheel(-3, 0, .began)
        wheel(-19, -2, .changed)
        wheel(-6, 0, .changed)
        try check(player.panel == .comments, "横移达到 28 点仍没有开始切换")
        try await Task.sleep(for: .milliseconds(80))
        wheel(-86, 0, .changed)
        wheel(0, 0, .ended)
        wheel(-140, 0, [], momentum: .began)
        wheel(-67, 0, [], momentum: .ended)
        try check(player.panel == .comments, "未正确切到评论，或惯性导致连续切栏")
        try await Task.sleep(for: .milliseconds(295))
        try capture("active", actionRect)
        try capture("comments")
        guard let comments = window.contentView?.hitTest(NSPoint(x: 860, y: 440))?.enclosingScrollView,
              comments !== initial, initial.isHiddenOrHasHiddenAncestor else { throw ClientError("评论区未单独接管交互") }
        // Validate actual AppKit command availability under the compact row style.
        let menuOpened = AsyncStream<[String]>.makeStream()
        let observing = NotificationCenter.default.addObserver(
            forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main
        ) { note in
            guard let menu = note.object as? NSMenu else { return }
            let timer = Timer(timeInterval: 0.08, repeats: false) { _ in
                menuOpened.continuation.yield(menu.items.filter { !$0.isHidden && $0.isEnabled }.map(\.title))
                menu.cancelTracking()
                menuOpened.continuation.finish()
            }
            RunLoop.main.add(timer, forMode: .common)
        }
        // A permanent vertical scroller moves the trailing menu inward.
        let edge = comments.contentView.convert(comments.contentView.bounds, to: nil).maxX
        try await click(edge - 24, top: 163)
        let timeout = Task {
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            menuOpened.continuation.finish()
        }
        var commands = [String]()
        for await titles in menuOpened.stream { commands = titles }
        timeout.cancel()
        NotificationCenter.default.removeObserver(observing)
        try check(commands == ["复制评论", "保存到本机笔记"], "评论菜单命令无效 \(commands)")
        print("PASS comment menu, copy and note commands active")

        try await author(789, 747, 118)
        try await author(789, 756, 125) // The verification badge must pass the click through.
        try await author(654, 794, 191)
        func expectThread(_ id: Int) throws {
            guard library.presentation.spaces.count == 1, case .replies(3, let target, 1)? = library.presentation.spaces.first?.route,
                  target.id == id else { throw ClientError("打开了错误的回复分支，目标 \(id)") }
        }
        try await click(856, top: 191)
        try expectThread(101)
        try await click(820, top: 236)
        try expectThread(1)
        try await click(790, top: 413)
        try check(library.presentation.spaces.isEmpty, "点击显示更多触发详情")
        try capture("expanded")
        try await click(806, top: 419)
        try expectThread(2)
        try await click(784, top: 446)
        try check(library.presentation.spaces.isEmpty, "点击收起触发详情")
        try await click(806, top: 322)
        try expectThread(2)
        print("PASS highlight author, highlight body and count routes; in-place expansion, last line and full detail")
        comments.contentView.scroll(to: NSPoint(x: 0, y: 90))
        comments.reflectScrolledClipView(comments.contentView)
        try await Task.sleep(for: .milliseconds(100))
        wheel(-60, 0, .began, y: 718)
        wheel(0, 0, .ended, y: 718)
        try check(player.panel == .parts, "第二次独立手势没有切到分集")
        wheel(-70, 0, .began)
        wheel(0, 0, .ended)
        try check(player.panel == .transcript, "分集之后没有切到文稿")
        wheel(-70, 0, .began)
        wheel(0, 0, .ended)
        try check(player.panel == .transcript, "最后一个选项越界")
        for expected in [Panel.parts, .comments, .related] {
            wheel(26, 0, .began)
            wheel(28, 1, .changed)
            wheel(0, 0, .ended)
            try check(player.panel == expected, "反向手势错误")
        }
        try await Task.sleep(for: .milliseconds(330))
        guard let scroll = window.contentView?.hitTest(NSPoint(x: 860, y: 440))?.enclosingScrollView else {
            throw ClientError("未找到推荐列表")
        }
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 75))
        scroll.reflectScrolledClipView(scroll.contentView)
        try await Task.sleep(for: .milliseconds(90))
        let before = scroll.contentView.bounds.minY
        print("sidebar before vertical", "active", NSApp.isActive, "key", window.isKeyWindow,
              "visible", window.occlusionState.contains(.visible), "original", initial === scroll,
              "hidden", scroll.isHiddenOrHasHiddenAncestor)
        wheel(0, 0, .mayBegin)
        try await Task.sleep(for: .milliseconds(18))
        wheel(0, 0, .began)
        // Give the trackpad samples distinct timestamps. A 54-point change
        // in the same instant as .began produces unpredictable momentum.
        for _ in 0..<6 {
            try await Task.sleep(for: .milliseconds(9))
            wheel(0, -9, .changed)
        }
        try await Task.sleep(for: .milliseconds(90))
        wheel(0, 0, .changed)
        try await Task.sleep(for: .milliseconds(80))
        let held = scroll.contentView.bounds.minY
        try check(abs(held - before - 54) < 2, "横向切换后无法向下滚动 \(before) → \(held)")
        wheel(0, 0, .ended)
        // Measure drag distance before lift and retention after native deceleration.
        try await Task.sleep(for: .milliseconds(550))
        let settled = scroll.contentView.bounds.minY
        print("vertical after swipe, held, settled", before, held, settled)
        try check(settled >= held - 1 && settled < scroll.documentView!.bounds.height - scroll.bounds.height,
                  "松手后滚动位置意外重置或跳到了底部")
        try await click(812, top: 24)
        try check(player.panel == .comments, "左对齐分段控件未切到评论")
        try await Task.sleep(for: .milliseconds(26))
        try capture("forward", top)
        try await Task.sleep(for: .milliseconds(222))
        let selectedList = window.contentView?.hitTest(NSPoint(x: 860, y: 440))?.enclosingScrollView
        try check(selectedList === comments && abs(comments.contentView.bounds.minY - 90) < 2,
                  "切栏重建了评论列表或滚动位置丢失")
        try await click(759, top: 24)
        try check(player.panel == .related, "左对齐分段控件未切回推荐")
        try await Task.sleep(for: .milliseconds(26))
        try capture("back", top)
        try await Task.sleep(for: .milliseconds(222))
        // Reverse mid-animation and ensure only one list is interactive.
        try await click(812, top: 24)
        try await click(759, top: 24)
        try await Task.sleep(for: .milliseconds(340))
        func sidebarScrolls(_ view: NSView) -> [NSScrollView] {
            if let list = view as? NSScrollView, (330...350).contains(list.bounds.width), list.bounds.height > 500 { return [list] }
            return view.subviews.flatMap(sidebarScrolls)
        }
        let retained = sidebarScrolls(window.contentView!)
        let shown = retained.filter { !$0.isHiddenOrHasHiddenAncestor }
        let hit = window.contentView?.hitTest(NSPoint(x: 860, y: 440))?.enclosingScrollView
        try check(player.panel == .related && retained.count == 2 && shown.count == 1 && shown.first === hit,
                  "快速反向切换后隐藏页仍可交互或滚动视图重复")
        try check(initial === scroll && scroll === hit && abs(scroll.contentView.bounds.minY - settled) < 2,
                  "切栏重建了推荐列表或滚动位置丢失")
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
        try await Task.sleep(for: .milliseconds(110))
        try await author(456, 865, 103)
        print("PASS interrupted animation leaves one interactive sidebar")
        print("PASS player sidebar two directions, successive gestures, inertia, bounds, diagonal and outside regions")

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PagingFixture.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let model = PostModel(api: BiliService(session: session))
        model.tab = "video"
        model.creators.items = [CommunityRow(id: "11", title: "林间漫步", detail: "有新动态", mid: 321),
                                CommunityRow(id: "12", title: "云上看海", detail: "", mid: 322)]
        let people = FollowingCreators(library: library, model: model, people: model.creators, owner: 123)
        window.contentView = NSHostingView(rootView: people.frame(width: 1060, height: 740, alignment: .topLeading)
            .background(Color.white).environment(\.colorScheme, .light))
        try await Task.sleep(for: .milliseconds(120))
        let count = PagingFixture.followRequests
        try await click(88, top: 20)
        try check(model.selectedCreator?.mid == 321 && library.presentation.spaces.isEmpty, "点击头像未筛选动态")
        try capture("creator-filter", NSRect(x: 0, y: 0, width: 525, height: 55))
        try await click(88, top: 20)
        try await Task.sleep(for: .milliseconds(220))
        try check(model.selectedCreator == nil && model.tab == "video" && !model.items.isEmpty &&
                  PagingFixture.followRequests == count + 2, "读取中再次点击同一头像没有恢复原分类")
        try await click(132, top: 20)
        try await Task.sleep(for: .milliseconds(180))
        try check(model.selectedCreator?.mid == 321 && model.items.first?.mid == 321, "昵称没有筛选作者")
        try await click(246, top: 20)
        try await Task.sleep(for: .milliseconds(180))
        try check(model.selectedCreator?.mid == 322 && model.items.first?.mid == 322, "无法切换作者")
        model.keyword = "过期的筛选词"
        try await click(246, top: 20)
        try check(model.selectedCreator == nil && model.keyword.isEmpty && model.items.first?.mid == 0 &&
                  library.presentation.spaces.isEmpty, "再次点击头像没有取消筛选")
        try await author(321, 204, 20)
        try check(model.selectedCreator == nil && PagingFixture.followRequests == count + 5, "个人空间入口误触筛选")
        print("PASS creator avatar toggles even during load, switch, clear, category and profile isolation")
    }
}

extension PagingCheck {
    // ./build.sh paging --scroll-hit --episodes
    private static func episodeCards() async throws {
        let library = Library()
        let player = library.player
        let bvid = "BV0000000001"
        let pages: [Object] = (1...50).map { i in
            ["cid": i, "part": "章节 \(i)", "duration": 60 + i, "first_frame": "//example.org/\(i).jpg"]
        }
        let arc: Object = ["stat": ["view": 120000, "danmaku": 567], "pic": "//example.org/cover.jpg", "pubdate": 1733924188]
        let entry: Object = ["bvid": bvid, "title": "分集定位测试", "pages": pages, "arc": arc]
        let data: Object = ["ugc_season": ["sections": [["episodes": [entry]]]]]
        var rows = BiliService.collection(data, author: "作者")
        try check(rows.count == 50 && rows[29].video.cid == 30 && rows[29].video.duration == 90, "未展开合集中的多 P")
        try check(rows[29].video.cover == "https://example.org/30.jpg" && rows[29].stats.views == 120000
                  && rows[29].stats.scope == "全稿" && rows[29].stats.danmaku == nil, "分 P 封面或全稿统计错误")
        let local = BiliService.episodeStats(["stat": ["view": 123]], parent: arc, scope: "全稿")
        try check(local.views == 123 && local.scope.isEmpty, "独立播放量应优先")
        // Leave covers empty for the offline UI fixture.
        rows = rows.map { item in
            var video = item.video
            video.cover = ""
            return CollectionEntry(video: video, stats: item.stats)
        }
        let parts = rows.map { Part(id: $0.video.cid, name: $0.video.title, duration: $0.video.duration, stats: $0.stats) }
        player.video = rows[29].video
        player.detail = Detail(video: player.video, aid: 3, summary: "", parts: parts, avatar: "", counts: .init(likes: 0, comments: 0), collection: rows)
        player.part = parts[29]
        player.panel = .collection
        let window = host(WatchView(library: library, player: player).pointerControls()
            .background(Color.white).environment(\.colorScheme, .light))
        defer { window.orderOut(nil) }
        window.makeKeyAndOrderFront(nil)

        @discardableResult func centered(_ name: String, row: Int, count: Int = 50) async throws -> NSScrollView {
            try await Task.sleep(for: .milliseconds(420))
            guard let root = window.contentView,
                  let scroll = root.hitTest(CGPoint(x: 875, y: 408))?.enclosingScrollView else {
                throw ClientError("未命中分集列表")
            }
            if let dir = ProcessInfo.processInfo.environment["PILI_SIDEBAR_SNAPSHOTS"] {
                let rect = NSRect(x: 720, y: 0, width: 340, height: 740)
                let bitmap = root.bitmapImageRepForCachingDisplay(in: rect)!
                root.cacheDisplay(in: rect, to: bitmap)
                let path = URL(fileURLWithPath: dir).appendingPathComponent("episodes-" + name + ".png")
                try bitmap.representation(using: .png, properties: [:])!.write(to: path)
            }
            let height = scroll.documentView!.bounds.height
            let position = scroll.contentView.bounds.midY / height * CGFloat(count) + 0.5
            print(name, "expected", row, "center", position)
            try check(abs(position - CGFloat(row)) < 1, "未定位到当前播放的分集")
            return scroll
        }
        let scroll = try await centered("collection", row: 30)
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
        try await Task.sleep(for: .milliseconds(120))
        try check(scroll.contentView.bounds.minY < 10, "用户无法离开当前播放位置")
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            NSApp.sendEvent(NSEvent.mouseEvent(with: type, location: CGPoint(x: 1031, y: 671), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!)
        }
        try await centered("locator", row: 30)
        player.panel = .parts
        try await centered("parts", row: 30)
        player.part = parts[38]
        try await centered("next", row: 39)
        player.reversedEpisodes = true
        try await centered("reverse", row: 12)

        guard CommandLine.arguments.contains("--episode-read") else { return }
        let api = BiliService()
        let list = try await api.detail("BV1YRxn6jE6e").collection
        let multi = try await api.detail("BV1Mb411e7re")
        let season = try await api.seriesDetail(Video(id: "ss25733", title: ""))
        let covered = list.filter { !$0.video.cover.isEmpty && $0.video.duration > 0 && $0.stats.views != nil }
        print("public collection cards", covered.count, "/", list.count)
        try check(!list.isEmpty && covered.count == list.count, "公有合集缺少元数据")
        for item in [multi, season] {
            let complete = item.parts.filter { !$0.cover.isEmpty && $0.duration > 0 && $0.stats.views != nil }
            print(item.video.id, "cards", complete.count, "/", item.parts.count, "distinct covers",
                  Set(item.parts.map(\.cover)).count, "scope", item.parts.first?.stats.scope ?? "")
            try check(!complete.isEmpty && complete.count == item.parts.count, "分集缺少元数据")
        }
        let middle = list.count / 2
        let selected = list[middle].video
        player.reversedEpisodes = false
        player.video = selected
        player.detail = Detail(video: selected, aid: 1, summary: "", parts: [], avatar: "", counts: .init(likes: 0, comments: 0), collection: list)
        player.part = Part(id: selected.cid, name: selected.title, duration: selected.duration)
        player.panel = .collection
        try await Task.sleep(for: .seconds(2))
        try await centered("public", row: middle + 1, count: list.count)
    }
}

extension PagingCheck {
    private static func pullPanels() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PagingFixture.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let api = BiliService(session: session)
        let library = Library(api: api)
        let player = Playback(api: api)
        player.video = Video(id: "BV0000000001", title: "测试视频")
        player.detail = Detail(video: player.video, aid: 3, summary: "", parts: [],
                               avatar: "", counts: .init(likes: 0, comments: 1))
        player.clock.time = 125
        player.moreComments = false
        player.comments = [Comment(id: 7, author: "作者", avatar: "", vip: false, text: "原评论", likes: 0)]
        let window = host(WatchView(library: library, player: player))
        defer { player.close(); window.orderOut(nil) }
        window.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(300))
        func markers(_ view: NSView) -> [FeedRefresh.Indicator] {
            if let found = view as? FeedRefresh.Indicator { return [found] }
            return view.subviews.flatMap(markers)
        }
        func pull(_ point: CGPoint, capture: Bool = false) async throws {
            let views = markers(window.contentView!)
            try check(views.count == 1, "侧栏需要一个刷新手势")
            for (phase, dy): (NSEvent.Phase, Int32) in [(.began, 20), (.changed, 96), (.ended, 0), (.ended, 0)] {
                let event = FixtureWheel(window, at: point, dx: 0, dy: dy, phase: phase)
                for marker in views { marker.observe(event) }
                if phase == .changed && capture, let dir = ProcessInfo.processInfo.environment["PILI_PULL_SHOTS"] {
                    try await Task.sleep(for: .milliseconds(90))
                    let shot = Process()
                    shot.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                    shot.arguments = ["-x", "-o", "-l" + String(window.windowNumber), dir + "/comments.png"]
                    try shot.run()
                    while shot.isRunning { try await Task.sleep(for: .milliseconds(10)) }
                    try check(shot.terminationStatus == 0, "无法记录评论下拉动画")
                }
            }
            try await Task.sleep(for: .milliseconds(200))
        }
        try await pull(CGPoint(x: 350, y: 480))
        try check(PagingFixture.sideRequests == [0,0], "视频区域误触发右栏刷新")
        let point = CGPoint(x: 860, y: 370)
        try await pull(point)
        print("related", PagingFixture.sideRequests, player.related.first?.id ?? "empty")
        try check(player.related.first?.id == "BV0000000002" && PagingFixture.sideRequests == [1,0],
                  "推荐下拉未独立刷新")
        player.panel = .comments
        try await Task.sleep(for: .milliseconds(340))
        try await pull(CGPoint(x: 860, y: 715))
        try check(PagingFixture.sideRequests == [1,0], "切栏按钮误触发评论刷新")
        try await pull(point, capture: true)
        print("comments", PagingFixture.sideRequests, player.comments.first?.id ?? 0)
        try check(player.comments.first?.id == 26 && PagingFixture.sideRequests == [1,1],
                  "评论下拉未独立刷新")
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            NSApp.sendEvent(NSEvent.mouseEvent(with: type, location: NSPoint(x: 945, y: 666), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!)
        }
        try await Task.sleep(for: .milliseconds(250))
        try check(PagingFixture.sideRequests == [1,2], "刷新按钮未独立刷新评论")
        try check(player.clock.time == 125 && player.detail?.aid == 3, "刷新改变了视频进度或详情")
        print("PASS player panel pull isolation, single release, hidden tab and progress")
    }

    private static func pullHome() async throws {
        ImageStore.fixture = HomeCoverFixture.self
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PagingFixture.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let library = Library(api: BiliService(session: session))
        library.select(.home)
        let window = NSWindow(contentRect: NSRect(x: 100, y: 80, width: 1060, height: 740),
                              styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        defer { window.orderOut(nil) }
        let root = NSHostingView(rootView: NavigationSplitView {
            Text("侧栏")
        } detail: {
            Feed(library: library).pointerControls().navigationTitle("推荐")
                .toolbar { Button("刷新", systemImage: "arrow.clockwise", action: library.reload) }
        })
        root.sizingOptions = []
        window.toolbar = NSToolbar(identifier: "home")
        window.contentView = root
        window.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(500))
        let point = CGPoint(x: 560, y: 345)
        func indicator(_ view: NSView) -> FeedRefresh.Indicator? {
            if let found = view as? FeedRefresh.Indicator { return found }
            for child in view.subviews { if let marker = indicator(child) { return marker } }
            return nil
        }
        guard let grid = root.hitTest(point)?.enclosingScrollView as? VideoScrollView, let doc = grid.documentView,
              let marker = indicator(root), library.items.count == 24 else { throw ClientError("首页推荐未就绪") }
        let retain = RecommendationRules().retain
        let defaults = UserDefaults.standard
        let showTip = retain && (defaults.object(forKey: "savedRcmdTip") == nil || defaults.bool(forKey: "savedRcmdTip"))
        func tips() -> [NSButton] {
            doc.subviews.compactMap { $0 as? NSButton }.filter { $0.title.contains("上次看到这里") }
        }
        try check(tips().isEmpty, "首屏不应显示上次位置")
        func wheel(_ dy: Int32, _ phase: NSEvent.Phase, dx: Int32 = 0, momentum: NSEvent.Phase = []) {
            // Run the local monitor before moving the clip, just as AppKit does.
            marker.observe(FixtureWheel(window, at: point, dx: dx, dy: dy, phase: phase, momentum: momentum))
            if dy != 0 {
                let y = max(-grid.contentInsets.top, grid.contentView.bounds.minY - CGFloat(dy))
                grid.contentView.scroll(to: .init(x: 0, y: y))
                grid.reflectScrolledClipView(grid.contentView)
            }
        }
        func pull(start: CGFloat, delta: Int32 = 17, events: Int = 10) async throws {
            grid.contentView.scroll(to: .init(x: 0, y: start - grid.contentInsets.top))
            grid.reflectScrolledClipView(grid.contentView)
            wheel(0, .mayBegin)
            try await Task.sleep(for: .milliseconds(18))
            wheel(0, .began, dx: 1)
            for _ in 0..<events {
                try await Task.sleep(for: .milliseconds(10))
                wheel(delta, .changed)
            }
            try check(!library.refreshing, "还没松手就更新推荐")
            print("pull", start, "held", grid.contentView.bounds.minY + grid.contentInsets.top)
            wheel(0, .ended)
            wheel(0, .ended)
        }
        func verify(_ n: Int) async throws {
            let old = library.items
            var blank = 0
            var missing: Int?
            for _ in 0..<45 {
                if library.items.isEmpty || grid.window == nil || grid.documentView !== doc { blank += 1 }
                if missing == nil, library.items != old, let batch = library.homeCovers {
                    missing = library.items.prefix(batch.count).filter {
                        ImageStore.shared.cachedBitmap("\($0.cover)@\(batch.width)") == nil
                    }.count
                }
                try await Task.sleep(for: .milliseconds(9))
            }
            print("home", n, "requests", PagingFixture.homeRequests, "blank", blank, "first", library.items.first?.title ?? "-")
            try check(missing == 0, "新首屏替换时有 \(missing ?? -1) 张本地封面未就绪")
            try check(PagingFixture.homeRequests == n && library.items.first?.title == "推荐 \(n)-0"
                      && old != library.items && blank == 0, "推荐未刷新、重复请求或网格闪空")
            try check(Array(library.items.dropFirst(24)) == (retain ? old : []), "上次推荐丢失、次序错误或关闭保留后仍有旧视频")
            try check(tips().count == (showTip ? 1 : 0), "位置提示重复、丢失或未隐藏")
        }
        try await pull(start: 410)
        try await Task.sleep(for: .milliseconds(340))
        wheel(0, .began, dx: 17)
        wheel(125, .changed)
        wheel(0, .ended)
        wheel(121, [], momentum: .began)
        wheel(0, [], momentum: .ended)
        try await Task.sleep(for: .milliseconds(420))
        try check(PagingFixture.homeRequests == 1, "未到顶部、横移或惯性时刷新了推荐")
        try await pull(start: 0)
        try await verify(2)
        library.reload()
        try await verify(3)
        try await pull(start: 50, delta: 170, events: 1)
        try await verify(4)
        library.select(.saved)
        try check(library.previousStart == nil, "其他分类出现首页刷新提示")
        library.select(.home)
        try await Task.sleep(for: .milliseconds(220))
        try check(PagingFixture.homeRequests == 4 && library.items.first?.title == "推荐 4-0", "切回推荐时意外刷新")
        if showTip {
            guard let card = tips().first else { throw ClientError("切回推荐后丢失提示") }
            let before = library.items
            library.loadMore()
            try await Task.sleep(for: .milliseconds(350))
            try check(library.items.count == before.count + 24 && library.items.starts(with: before)
                      && library.items.last?.title == "推荐 5-23" && library.previousStart == 24,
                      "分页未接在旧推荐末尾或位置提示移动")
            grid.contentView.scroll(to: CGPoint(x: 0, y: card.frame.minY - 80 - grid.contentInsets.top))
            grid.reflectScrolledClipView(grid.contentView)
            try await Task.sleep(for: .milliseconds(90))
            let cells = doc.subviews.compactMap { $0 as? NSButton }.filter { !$0.isHidden }
                .sorted { $0.frame.minY == $1.frame.minY ? $0.frame.minX < $1.frame.minX : $0.frame.minY < $1.frame.minY }
            guard let index = cells.firstIndex(of: card), index > 0, index + 1 < cells.count else {
                throw ClientError("刷新卡片未在网格中")
            }
            try check(cells[index - 1].accessibilityLabel() == "推荐 4-23"
                      && cells[index + 1].accessibilityLabel() == "推荐 3-0"
                      && cells.allSatisfy { $0 === card || !$0.frame.intersects(card.frame) }, "分界卡片覆盖或错位")
            card.performClick(nil)
            try await verify(6)
            try check(abs(grid.contentView.bounds.minY + grid.contentInsets.top) < 1, "点击分界卡未回到顶部")
            print("PASS restored marker, paging after old tail, adjacent cards and click to refresh")
        }
        print("home retain", retain, "tip", showTip, "items", library.items.count)
        print("PASS toolbar, top and mid-list pulls, momentum isolation and retained grid")
    }

    private static func pullToRefresh() async throws {
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: "pullToRefresh")
        let height = defaults.object(forKey: "refreshDisplacement")
        defer {
            defaults.set(previous, forKey: "pullToRefresh")
            defaults.set(height, forKey: "refreshDisplacement")
        }
        defaults.set(true, forKey: "pullToRefresh")
        defaults.removeObject(forKey: "refreshDisplacement")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PagingFixture.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let library = Library(api: BiliService(session: session))
        library.select(.hot)
        let window = host(Feed(library: library))
        defer { window.orderOut(nil) }
        window.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(400))
        guard let view = find(window.contentView!) as? VideoScrollView else { throw ClientError("未进入网格") }
        func marker(_ view: NSView) -> FeedRefresh.Indicator? {
            if let value = view as? FeedRefresh.Indicator { return value }
            for sub in view.subviews { if let value = marker(sub) { return value } }
            return nil
        }
        guard let overlay = marker(window.contentView!) else { throw ClientError("未挂载刷新手势") }
        print("pull overlay", overlay.visibleRect, "scroll", view.contentView.bounds)
        let point = NSPoint(x: 501, y: 320)
        func event(_ phase: NSEvent.Phase, _ y: Int32, dx: Int32 = 0, inertia: NSEvent.Phase = []) {
            // Dispatch only to the recognizer. AppKit's own gesture driver
            // expects private, hardware-only fields absent in FixtureWheel.
            overlay.observe(FixtureWheel(window, at: point, dx: dx, dy: y, phase: phase, momentum: inertia))
        }
        func move(_ y: CGFloat) {
            view.contentView.scroll(to: NSPoint(x: 0, y: y))
            view.reflectScrolledClipView(view.contentView)
        }
        move(220)
        event(.began, 20)
        event(.changed, 120)
        event(.ended, 0)
        move(0)
        event(.began, 3, dx: 46)
        event(.changed, 125)
        event(.ended, 0)
        event(.began, 40)
        event(.changed, 85)
        event(.changed, -72)
        event(.ended, 0)
        event([], 120, inertia: .changed)
        event(.began, 20)
        event(.changed, 48)
        event(.ended, 0)
        try await Task.sleep(for: .milliseconds(260))
        try check(PagingFixture.requests == [1], "中段、横向、反向或惯性滚动误触刷新")
        defaults.set(40, forKey: "refreshDisplacement")
        try await Task.sleep(for: .milliseconds(120))
        event(.began, 88)
        event(.ended, 0)
        try await Task.sleep(for: .milliseconds(230))
        try check(PagingFixture.requests == [1], "修改指示器高度后未更新刷新距离")
        defaults.set(20, forKey: "refreshDisplacement")
        try await Task.sleep(for: .milliseconds(120))
        event(.began, 70)
        event(.ended, 0)
        defaults.set(false, forKey: "pullToRefresh")
        try await Task.sleep(for: .milliseconds(120))
        event(.began, 30)
        event(.changed, 145)
        event(.ended, 0)
        try await Task.sleep(for: .milliseconds(260))
        try check(PagingFixture.requests == [1], "关闭下拉刷新后仍触发或回弹未取消")
        defaults.set(true, forKey: "pullToRefresh")
        try await Task.sleep(for: .milliseconds(120))
        move(0)
        event(.began, 30)
        event(.changed, 82)
        guard let disc = overlay.layer?.sublayers?.first else { throw ClientError("没有刷新标识") }
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            try check(abs(overlay.bounds.maxY - disc.position.y - 79) < 0.1, "没有在 103.5 点限制指示器行程")
        }
        event(.changed, -43)
        try check(abs(overlay.bounds.maxY - disc.position.y - 44.5) < 0.1, "回推后未跟随手势，或停靠高度不正确")
        if let dir = ProcessInfo.processInfo.environment["PILI_PULL_SHOTS"] {
            try await Task.sleep(for: .milliseconds(90))
            let shot = Process()
            shot.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            shot.arguments = ["-x","-o","-l" + String(window.windowNumber), dir + "/armed.png"]
            try shot.run()
            while shot.isRunning { try await Task.sleep(for: .milliseconds(10)) }
            try check(shot.terminationStatus == 0, "无法记录下拉动画")
        }
        try check(!library.refreshing, "未松手就刷新")
        event(.ended, 0)
        event(.ended, 0)
        try check(PagingFixture.requests == [1], "应在回弹结束后才刷新")
        try await Task.sleep(for: .milliseconds(280))
        print("pull requests", PagingFixture.requests)
        try check(PagingFixture.requests == [1,1] && library.items.count == 40, "下拉未刷新或重复插入")
        print("PASS 68/69 release, 103.5 clamp, live height, disable during snap and one request after snap")
        // Incomplete phase sequences can occur when a surface acquires
        // focus or the first page finishes loading under the fingers.
        func verifyPull(_ name: String, _ gesture: () -> Void) async throws {
            move(0)
            let before = PagingFixture.requests.count
            gesture()
            try await Task.sleep(for: .milliseconds(320))
            try check(PagingFixture.requests.count == before + 1 && PagingFixture.requests.last == 1,
                      "\(name) 没有且仅有一次刷新")
            print("PASS", name)
        }
        try await verifyPull("first observed change") {
            event(.changed, 29); event(.changed, 40); event(.ended, 0)
        }
        try await verifyPull("release delta") {
            event(.began, 25); event(.changed, 40); event(.ended, 4)
        }
        try await verifyPull("coalesced release and momentum") {
            event(.began, 29); event(.changed, 40); event(.ended, 0, inertia: .began)
            event([], 160, inertia: .changed); event([], 0, inertia: .ended)
        }
        try await verifyPull("direct momentum handoff") {
            event(.began, 10); event(.changed, 60); event([], 40, inertia: .began); event([], 0, inertia: .ended)
        }
        try await verifyPull("slight diagonal start") {
            event(.began, 4, dx: 5); event(.changed, 90); event(.ended, 0)
        }
        try await verifyPull("release before the clip reflects a fast scroll to the top") {
            move(36)
            event(.began, 105); event(.ended, 0)
            move(0)
        }
        let settled = PagingFixture.requests.count
        event(.began, 0); event(.changed, 120); event(.cancelled, 0)
        event(.began, 30); event([], 100, inertia: .began); event([], 0, inertia: .ended)
        event(.began, 0, dx: 18); event(.changed, 90); event(.ended, 0)
        event(.began, 25); event([], 120); event(.ended, 0)
        try await Task.sleep(for: .milliseconds(260))
        try check(PagingFixture.requests.count == settled, "取消、横滑或惯性超出阈值时误触发刷新")
        print("PASS cancellation, horizontal gesture and momentum excluded")
        library.loadMore()
        try await Task.sleep(for: .milliseconds(65))
        try check(library.loading && library.canPullRefresh, "续页期间不能主动刷新")
        event(.began, 40); event(.changed, 50); event(.ended, 0)
        try await Task.sleep(for: .milliseconds(710))
        try check(PagingFixture.requests.suffix(2) == [2, 1] && library.items.count == 40 &&
                  !library.loading && !library.refreshing, "续页覆盖了主动刷新或游标未复位")
        print("PASS manual pull during a slow continuation")
        move(613)
        let old = view.contentView.bounds.minY
        let saved = library.scrollTarget
        library.select(.saved)
        try await Task.sleep(for: .milliseconds(130))
        library.select(.hot)
        try await Task.sleep(for: .milliseconds(260))
        guard let restored = find(window.contentView!) as? VideoScrollView else { throw ClientError("未恢复网格") }
        print("grid restore", old, restored.contentView.bounds.minY)
        try check(abs(restored.contentView.bounds.minY - old) < 1 && library.scrollTarget == saved,
                  "切回时丢失行内偏移")
        print("PASS top-only pull, release, reversal, inertia, horizontal isolation and exact grid position")
        library.account = Profile(name: "测试", avatar: "", mid: 42)
        library.select(.subscriptions)
        try await Task.sleep(for: .milliseconds(550))
        func page() throws -> NSScrollView {
            guard let scroll = window.contentView?.hitTest(point)?.enclosingScrollView else {
                throw ClientError("未命中关注动态滚动区域")
            }
            return scroll
        }
        let feed = try page()
        print("dynamic top", feed.contentView.bounds.minY, "inset", feed.contentInsets.top,
              "vertical", feed.hasVerticalScroller)
        guard let active = marker(window.contentView!), let posts = library.following,
              posts.items.count == 40 else { throw ClientError("未进入关注动态") }
        for (phase, delta): (NSEvent.Phase, Int32) in [(.began, 20), (.changed, 100), (.ended, 0)] {
            active.observe(FixtureWheel(window, at: point, dx: 0, dy: delta, phase: phase))
        }
        try await Task.sleep(for: .milliseconds(280))
        try check(PagingFixture.followRequests == 2, "关注动态下拉刷新未触发")
        feed.contentView.scroll(to: NSPoint(x: 0, y: 1580))
        feed.reflectScrolledClipView(feed.contentView)
        try await Task.sleep(for: .milliseconds(370))
        let target = posts.visiblePost
        library.select(.saved)
        try await Task.sleep(for: .milliseconds(135))
        library.select(.subscriptions)
        try await Task.sleep(for: .milliseconds(440))
        let back = try page()
        print("following return", target ?? "nil", posts.visiblePost ?? "nil", back.contentView.bounds.minY)
        try check(PagingFixture.followRequests == 3 && library.following === posts &&
                  target != nil && posts.visiblePost == target && back.contentView.bounds.minY > 900,
                  "动态列表未恢复同一条目")
        print("PASS following pull and restored visible post")
        func verifyTop(_ requests: Int, _ action: String) async throws {
            try await Task.sleep(for: .milliseconds(400))
            let current = try page()
            let y = current.contentView.bounds.minY + current.contentInsets.top
            print(action, "offset", y, "first", posts.visiblePost ?? "nil", "requests", PagingFixture.followRequests)
            try check(abs(y) < 1 && posts.visiblePost == posts.items.first?.id &&
                      PagingFixture.followRequests == requests, "手动刷新后没有回到首条动态")
            current.contentView.scroll(to: .init(x: 0, y: 1580))
            current.reflectScrolledClipView(current.contentView)
            try await Task.sleep(for: .milliseconds(180))
        }
        library.reload()
        try await verifyTop(4, "toolbar")
        library.select(.subscriptions)
        try await verifyTop(5, "reselect")
        library.refreshHead()
        try await verifyTop(6, "manual update")
        print("PASS manual refresh resets the timeline for unchanged IDs")
        posts.busy = true
        library.refreshHead()
        try await Task.sleep(for: .milliseconds(40))
        try check(library.refreshing && PagingFixture.followRequests == 6, "动态续页未完成就重新请求")
        posts.busy = false
        try await verifyTop(7, "during timeline load")
        posts.busy = true
        library.refreshHead()
        try await Task.sleep(for: .milliseconds(40))
        library.select(.saved)
        posts.busy = false
        try await Task.sleep(for: .milliseconds(160))
        try check(PagingFixture.followRequests == 7 && !library.refreshing, "离开后仍有待执行的刷新")
        print("PASS pending timeline refresh, navigation cancels it")
    }
}
