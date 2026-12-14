import AppKit
import SwiftUI

private final class SpaceFixture: URLProtocol {
    private static let lock = NSLock()
    private static var calls = [String: Int]()
    static func count(_ path: String) -> Int { lock.withLock { calls[path, default: 0] } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        Self.lock.withLock { Self.calls[url.path, default: 0] += 1 }
        let data: Object
        let empty = CommandLine.arguments.contains("--empty")
        switch url.path {
        case "/x/space/wbi/arc/search" where empty, "/x/polymer/web-space/seasons_series_list" where empty,
             "/x/v2/history/toview/web":
            data = [:]
        case "/42/video": data = [:]
        case "/x/web-interface/nav":
            let key = "https://fixture.invalid/" + String(repeating: "a", count: 32) + ".png"
            data = ["wbi_img": ["img_url": key, "sub_url": key]]
        case "/x/web-interface/card":
            data = ["card": ["name": "示例作者", "sign": "记录城市与自然的声音"], "archive_count": empty ? 0 : 36, "follower": 53421]
        case "/x/relation/relations":
            data = ["42": ["attribute": 0]]
        case "/x/space/wbi/arc/search":
            let titles = ["清晨的山谷", "沿江散步", "日落时分", "城市天际线", "海岛的夏天", "雨后的森林"]
            let second = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains(
                URLQueryItem(name: "pn", value: "2")) == true
            var rows = [Object]()
            let range = second ? 30..<36 : 0..<30
            for i in range {
                var row: Object = ["mid": 42, "author": "示例作者", "length": i == 0 ? "1:03:05" : "09:24"]
                row["bvid"] = String(format: "BV%010d", i + 1)
                row["title"] = titles[i % titles.count] + " · 第 \(i + 1) 集"
                row["play"] = 52831 + i * 3501
                row["video_review"] = 165 + i
                row["comment"] = 27 + i
                row["created"] = 1750000000 - i * 86400
                if i == 1 { row["is_union_video"] = 1 }
                if i == 2 { row["is_lesson_video"] = 1; row["length"] = "00:00" }
                rows.append(row)
            }
            data = ["list": ["vlist": rows], "page": ["count": 36]]
        case "/x/polymer/web-space/seasons_series_list":
            let meta: Object = ["season_id": 12, "total": 3, "name": "城市声音"]
            data = ["items_lists": ["seasons_list": [["meta": meta]]]]
        case "/x/polymer/web-space/seasons_archives_list":
            let clip: Object = ["bvid": "BV0000001111", "title": "片段", "duration": 618,
                                "pubdate": 1750000000, "stat": ["view": 1002, "danmaku": 54]]
            data = ["archives": [clip], "page": ["total": 1]]
        default:
            client?.urlProtocol(self, didFailWithError: ClientError("未设置离线数据 \(url.path)"))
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
    static func space() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SpaceFixture.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let api = BiliService(session: session)
        let library = Library(api: api)
        library.account = Profile(name: "测试用户", avatar: "", mid: 100)
        library.items = [Video(id: "home", title: "主窗口")]
        library.scrollTarget = "home"
        library.scrollOffset = 28
        library.selecting = true
        library.selection = ["home"]
        let root = NSHostingView(rootView: AuthorView(library: library, mid: 42, api: api).tint(.bili))
        root.sizingOptions = []
        let rect = NSRect(x: 64, y: 90, width: 970, height: 680)
        let window = NSWindow(contentRect: rect, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.title = "个人空间"
        window.contentView = root
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil); library.presentation.closeAll() }
        func scrollViews(_ view: NSView) -> [NSScrollView] {
            if let scroll = view as? NSScrollView { return [scroll] }
            return view.subviews.flatMap(scrollViews)
        }
        func grid() -> VideoScrollView? { scrollViews(root).compactMap { $0 as? VideoScrollView }.first }
        func refreshMarker() throws -> FeedRefresh.Indicator {
            func indicators(_ view: NSView) -> [FeedRefresh.Indicator] {
                if let marker = view as? FeedRefresh.Indicator { return [marker] }
                return view.subviews.flatMap(indicators)
            }
            let markers = indicators(window.contentView!)
            try check(markers.count == 1, "下拉刷新入口缺失或重复")
            return markers[0]
        }
        func pull(_ scroll: NSView) async throws {
            let marker = try refreshMarker()
            let point = scroll.convert(NSPoint(x: scroll.bounds.midX, y: scroll.bounds.midY), to: nil)
            for (phase, dy) in [(NSEvent.Phase.began, 30), (.changed, 90), (.ended, 0), (.ended, 0)] {
                marker.observe(FixtureWheel(window, at: point, dx: 0, dy: Int32(dy), phase: phase))
            }
            try await Task.sleep(for: .milliseconds(300))
        }
        func firstRow(_ grid: VideoScrollView) -> [NSButton] {
            let buttons = grid.documentView?.subviews.compactMap { $0 as? NSButton } ?? []
            return buttons.filter { !$0.isHidden && $0.frame.minY == 16 }.sorted { $0.frame.minX < $1.frame.minX }
        }
        try await Task.sleep(for: .milliseconds(450))
        func snapshot(_ name: String) async throws {
            guard let directory = ProcessInfo.processInfo.environment["PILI_SPACE_SNAPSHOTS"] else { return }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            process.arguments = ["-x", "-o", "-l\(window.windowNumber)", directory + "/\(name).png"]
            try process.run()
            while process.isRunning { try await Task.sleep(for: .milliseconds(20)) }
            try check(process.terminationStatus == 0, "空间截图失败")
        }
        if CommandLine.arguments.contains("--empty") {
            func capture(_ name: String) async throws {
                try await Task.sleep(for: .milliseconds(320))
                try await snapshot(name)
                let marker = try refreshMarker()
                let area = marker.convert(marker.bounds, to: nil)
                print(name, "window", window.contentView!.bounds, "refresh area", area)
                try check(abs(area.minY) < 1 && area.height > 0, "空页面无法从底部下拉刷新")
            }
            try await capture("space-empty")
            try await pull(root)
            try check(SpaceFixture.count("/x/space/wbi/arc/search") == 2, "空投稿没有响应下拉")
            window.setContentSize(.init(width: 390, height: 245))
            try await capture("space-small")
            window.setContentSize(rect.size)
            try await Task.sleep(for: .milliseconds(150))
            try await selectTab(100)
            try await capture("channel-empty")
            try await pull(root)
            try check(SpaceFixture.count("/x/polymer/web-space/seasons_series_list") == 2, "空频道没有单独刷新")
            library.select(.later)
            window.toolbar = NSToolbar(identifier: "empty")
            let feed = NSHostingView(rootView: NavigationSplitView {
                Text("侧栏")
            } detail: {
                Feed(library: library).pointerControls().navigationTitle("空列表")
                    .toolbar { Button("刷新", systemImage: "arrow.clockwise", action: library.reload) }
            })
            feed.sizingOptions = []
            window.contentView = feed
            try await capture("later-empty")
            try await pull(feed)
            try check(SpaceFixture.count("/x/v2/history/toview/web") == 2, "空稍后再看没有刷新")
            library.select(.saved)
            try await capture("saved-empty")
            library.select(.downloads)
            try await capture("downloads-empty")
            print("PASS empty profile, channel, watch later, saved and offline pages")
            return
        }
        guard let first = grid(), let card = firstRow(first).first else { throw ClientError("未显示个人空间视频网格") }
        let wide = firstRow(first).count
        try check(wide > 1, "宽窗口未分列")
        try await snapshot("space")
        // No presenter is attached, so the route can be checked without video playback.
        card.performClick(nil)
        guard case .playback(let video, nil)? = library.presentation.spaces.first?.route,
              video.id == "BV0000000001", video.duration == 3785, video.views == 52831 else {
            throw ClientError("空间点击未打开对应视频或时长、播放量异常")
        }
        library.presentation.closeAll()
        window.setContentSize(.init(width: 500, height: 680))
        try await Task.sleep(for: .milliseconds(160))
        let narrow = firstRow(first).count
        try await snapshot("space-narrow")
        window.setContentSize(rect.size)
        try await Task.sleep(for: .milliseconds(160))
        try check(narrow > 0 && narrow < wide && firstRow(first).count == wide, "个人空间缩放后分列异常")
        print("PASS space grid", wide, narrow, wide, "columns, card open, duration", video.duration, "views", video.views)
        first.contentView.scroll(to: .init(x: 0, y: 427))
        first.reflectScrolledClipView(first.contentView)
        try await Task.sleep(for: .milliseconds(90))
        let before = first.contentView.bounds.minY
        func click(_ point: CGPoint) async throws {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                NSApp.postEvent(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    eventNumber: 1, clickCount: 1, pressure: 1)!, atStart: false)
            }
            try await Task.sleep(for: .milliseconds(250))
        }
        func tabBar() throws -> NSScrollView {
            guard let tabs = scrollViews(root).first(where: { $0.bounds.width > 300 && $0.bounds.height < 60 }) else {
                throw ClientError("找不到个人空间标签栏")
            }
            return tabs
        }
        func selectTab(_ x: CGFloat) async throws {
            let tabs = try tabBar()
            try await click(tabs.convert(NSPoint(x: x, y: tabs.bounds.midY), to: nil))
        }
        let bar = try tabBar()
        let anchor = bar.convert(bar.bounds, to: nil)
        if CommandLine.arguments.contains("--social-input") {
            let region = NSPoint(x: 480, y: 250)
            try await socialSwipe(window, point: .init(x: anchor.midX, y: anchor.midY), dx: -120)
            try check(grid() != nil, "页签栏横滑误切换分类")
            try await socialSwipe(window, point: region, dx: -120)
            try check(grid() == nil && SpaceFixture.count("/x/polymer/web-space/seasons_series_list") == 1,
                      "空间横滑未进入合集")
            try await socialSwipe(window, point: region, dx: 120)
            try check(abs((grid()?.contentView.bounds.minY ?? 0) - before) < 1, "横滑返回未恢复位置")
            print("PASS horizontal channel switching, tab strip isolation and exact restored position")
            return
        }
        try await selectTab(100)
        try check(grid() == nil && SpaceFixture.count("/x/polymer/web-space/seasons_series_list") == 1
                  && library.presentation.spaces.isEmpty, "合集未在原空间打开")
        let current = try tabBar()
        let channelFrame = current.convert(current.bounds, to: nil)
        try check(channelFrame == anchor, "切换栏目后个人空间的频道栏发生位移")
        print("PASS tab bar stays at", anchor, "across videos and series")
        try await snapshot("space-series")
        guard let channel = scrollViews(root).first(where: { $0.bounds.height > 100 }) else {
            throw ClientError("未找到频道列表")
        }
        try await pull(channel)
        try check(SpaceFixture.count("/x/polymer/web-space/seasons_series_list") == 2
                  && SpaceFixture.count("/x/space/wbi/arc/search") == 1, "频道没有单独刷新")
        guard let list = scrollViews(root).first(where: { $0.bounds.height > 100 }),
              let listDoc = list.documentView else { throw ClientError("合集列表未显示") }
        try await click(listDoc.convert(CGPoint(x: 65, y: 23), to: nil))
        guard let playlist = grid(), let clip = firstRow(playlist).first else { throw ClientError("合集网格未显示") }
        clip.performClick(nil)
        guard case .playback(let item, nil)? = library.presentation.spaces.first?.route,
              item.id == "BV0000001111", item.duration == 618, item.spaceInfo?.danmaku == 54 else {
            throw ClientError("合集视频点击或解析失败")
        }
        library.presentation.closeAll()
        print("PASS embedded playlist video grid and playback target")
        try await selectTab(35)
        guard let restored = grid() else { throw ClientError("未返回视频网格") }
        let after = restored.contentView.bounds.minY
        print("space scroll", before, after)
        try check(before > 0 && abs(before - after) < 1 && SpaceFixture.count("/x/space/wbi/arc/search") == 1,
                  "切回视频时重新抓取投稿或丢失位置")
        guard let doc = restored.documentView else { throw ClientError("视频列表为空") }
        let height = doc.frame.height
        let bottom = height - restored.contentView.bounds.height
        restored.contentView.scroll(to: .init(x: 0, y: bottom))
        restored.reflectScrolledClipView(restored.contentView)
        try await Task.sleep(for: .milliseconds(470))
        try check(doc.frame.height > height && abs(restored.contentView.bounds.minY - bottom) < 1
                  && SpaceFixture.count("/x/space/wbi/arc/search") == 2, "空间续页失效或导致跳动")
        restored.contentView.scroll(to: .zero)
        restored.reflectScrolledClipView(restored.contentView)
        try await pull(restored)
        try check(SpaceFixture.count("/x/space/wbi/arc/search") == 3 && SpaceFixture.count("/x/web-interface/card") == 2
                  && doc.frame.height == height && abs(restored.contentView.bounds.minY) < 1,
                  "下拉未刷新个人空间资料和投稿首页")
        print("PASS profile and channel pulls refresh only the current page, once each")
        try check(library.scrollTarget == "home" && library.scrollOffset == 28 && library.selecting
                  && library.selection == ["home"] && library.items.map(\.id) == ["home"], "空间影响主窗口选择或位置")
        print("PASS inline channel, cached video return, stable pagination and main selection/scroll isolation")
    }
}

private final class FollowFixture: URLProtocol {
    private static let lock = NSLock()
    private static var groups = [[Int]]()
    static var reads: [[Int]] { lock.withLock { groups } }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let url = request.url, url.path == "/x/relation/relations", request.httpMethod == "GET",
              let fields = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let ids = fields.first(where: { $0.name == "fids" })?.value else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        let batch = ids.split(separator: ",").compactMap { Int($0) }.sorted()
        let first = Self.lock.withLock { Self.groups.append(batch); return Self.groups.count == 1 }
        let data: Object = first ? ["102": ["attribute": 2], "104": ["attribute": 6]] : [:]
        let bytes = try! JSONSerialization.data(withJSONObject: ["code": 0, "data": data])
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
            headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: bytes)
        client?.urlProtocolDidFinishLoading(self)
    }
}

extension PagingCheck {
    static func videoLabels() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FollowFixture.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let library = Library(api: BiliService(session: session))
        library.account = Profile(name: "甲", avatar: "", mid: 11)
        let reasons = ["点赞飙升", "百万播放", "", "这是一条特别长的推荐原因，不能挤掉昵称", ""]
        var videos = reasons.enumerated().map { i, reason -> Video in
            var input: Object = ["bvid": "BV000000000\(i)", "title": "视频 \(i + 1)", "duration": 204,
                "owner": ["mid": i == 4 ? 102 : 101 + i, "name": i == 3 ? "给昵称预留足够位置的作者" : "作者\(i + 1)"],
                "rcmd_reason": ["content": reason], "stat": ["view": 18202]]
            if i == 0 { input["is_followed"] = 1 }
            return Video.space(input)!
        }
        videos.append(Video(id: "ss10", title: "番剧", author: "更新至第 10 集"))
        for i in videos.indices where videos[i].showsUploader {
            videos[i].spaceInfo = SpaceVideoInfo(published: 1750000000, danmaku: 109, comments: 127, views: 18202)
        }
        library.section = .hot
        library.items = videos
        let window = host(VideoGrid(library: library).background(Color.white))
        defer { window.orderOut(nil) }
        func labels(_ target: NSWindow) throws -> [String] {
            guard let doc = find(target.contentView!)?.documentView else { throw ClientError("未挂载网格") }
            return doc.subviews.compactMap { ($0 as? NSButton)?.accessibilityLabel() }
        }
        func snapshot(_ target: NSWindow, _ name: String) async throws {
            guard let path = ProcessInfo.processInfo.environment["PILI_VIDEO_LABELS"] else { return }
            let shot = Process()
            shot.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            shot.arguments = ["-x", "-o", "-l\(target.windowNumber)", path + "/" + name + ".png"]
            try shot.run()
            while shot.isRunning { try await Task.sleep(for: .milliseconds(10)) }
            try check(shot.terminationStatus == 0, "无法记录视频卡片")
        }
        try await Task.sleep(for: .milliseconds(420))
        func verify(_ target: NSWindow) throws {
            let text = try labels(target)
            try check(text.contains("视频 1，点赞飙升，已关注，UP主 作者1")
                && text.contains("视频 2，百万播放，已关注，UP主 作者2")
                && text.contains("视频 3，UP主 作者3") && text.contains("视频 5，已关注，UP主 作者5")
                && text.contains { $0.contains("已关注，UP主 给昵称") }
                && text.contains("番剧，更新至第 10 集"), "标记不正确 \(text)")
        }
        try verify(window)
        try await snapshot(window, "hot")
        for section in [SectionID.ranking, .weekly, .precious, .history, .later, .favorites, .saved, .home] {
            library.section = section
            try await Task.sleep(for: .milliseconds(45))
            try verify(window)
        }
        library.query = "示例搜索"
        try await Task.sleep(for: .milliseconds(100))
        try verify(window)
        let space = SpaceGridPage(videos: videos, position: .init(), more: false, load: {})
        let other = host(VideoGrid(library: library, space: space))
        defer { other.orderOut(nil) }
        other.appearance = NSAppearance(named: .darkAqua)
        try await Task.sleep(for: .milliseconds(300))
        try verify(other)
        try await snapshot(other, "space")
        try check(FollowFixture.reads == [[102, 103, 104]], "已知或重复作者被重新查询 \(FollowFixture.reads)")
        print("PASS badges on home, hot, ranking, weekly, precious, history, later, favorites, saved, search and space")
        var uncached = videos[2]
        uncached.mid = 105
        let rows = host(VStack(alignment: .leading) {
            PostVideoCard(library: library, card: PostVideo(uncached))
            ForEach([videos[0], videos[1], uncached, videos[3]]) { video in
                RelatedVideoRow(library: library, item: RelatedVideo(video: video, date: "2026-12-14", danmaku: 109))
            }
        }.padding().frame(width: 393).background(Color(nsColor: .windowBackgroundColor)))
        try await Task.sleep(for: .milliseconds(180))
        try check(FollowFixture.reads.count == 1, "动态或相关推荐仍为标签发起关注查询")
        print("PASS no follow lookup for post videos or related rows")
        try await snapshot(rows, "related")
        rows.orderOut(nil)
        library.creatorFollows.update(102, followed: false)
        try await Task.sleep(for: .milliseconds(85))
        for grid in [window, other] {
            try check(try labels(grid).contains("视频 2，百万播放，UP主 作者2"), "取消关注没有同步")
        }
        library.account = Profile(name: "乙", avatar: "", mid: 12)
        try await Task.sleep(for: .milliseconds(340))
        try check(FollowFixture.reads.count == 2 && !labels(window).contains { $0.contains("已关注，UP主 给昵称") },
                  "切换账号后复用了上一账号的关注")
        print("PASS one batch per account for three distinct missing IDs, cross-window change and account reset")
    }
}
