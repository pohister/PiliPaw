import AppKit
import SwiftUI
import WebKit

/// The first page scrolls normally. Following pages contain only two rows each,
/// so a prefetch window based on the last reusable cell can trigger repeatedly.
final class PagingFixture: URLProtocol {
    static let lock = NSLock()
    private static var pages = [Int]()
    static var requests: [Int] { lock.withLock { pages } }
    private static var related = 0
    private static var replies = 0
    static var sideRequests: [Int] { lock.withLock { [related, replies] } }
    private static var following = 0
    static var followRequests: Int { lock.withLock { following } }
    private static var home = 0
    static var homeRequests: Int { lock.withLock { home } }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        if let url = request.url, ["/x/web-interface/nav", "/x/web-interface/wbi/index/top/feed/rcmd",
                                   "/x/web-interface/wbi/search/type"].contains(url.path) {
            let data: Object
            if url.path.hasSuffix("/nav") {
                let key = "https://test.invalid/" + String(repeating: "a", count: 32) + ".png"
                data = ["wbi_img": ["img_url": key, "sub_url": key]]
            } else if url.path.hasSuffix("/search/type") {
                let fields = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                let title = ["keyword", "tids", "duration", "order", "page"].map { key in
                    fields.first { $0.name == key }?.value ?? "?"
                }.joined(separator: "/")
                data = ["numPages": 1, "result": [["bvid": "BV0000000001", "title": title]]]
            } else {
                let n = Self.lock.withLock { Self.home += 1; return Self.home }
                Thread.sleep(forTimeInterval: 0.12)
                data = ["item": (0..<24).map { i in
                    ["goto": "av", "bvid": String(format: "BV%010d", n * 100 + i), "title": "推荐 \(n)-\(i)",
                     "pic": "https://covers.invalid/\(n)-\(i).png"]
                }]
            }
            let bytes = try! JSONSerialization.data(withJSONObject: ["code": 0, "data": data])
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: bytes)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        if let url = request.url, ["/x/web-interface/archive/related", "/x/v2/reply"].contains(url.path) {
            let data: Any
            if url.path.hasSuffix("/related") {
                Self.lock.withLock { Self.related += 1 }
                data = [["bvid": "BV0000000002", "title": "新推荐"]]
            } else {
                Self.lock.withLock { Self.replies += 1 }
                data = ["replies": [["rpid": 26, "member": ["uname": "作者"], "content": ["message": "新评论"]]]]
            }
            let bytes = try! JSONSerialization.data(withJSONObject: ["code": 0, "data": data])
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: bytes)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        if let url = request.url, url.path.contains("/web-dynamic/") {
            var data: Object = [:]
            if url.path.hasSuffix("/uplist") {
                data["items"] = [["mid": 25, "uname": "下一页作者"] as Object]
            }
            if url.path.hasSuffix("/feed/all") {
                Self.lock.withLock { Self.following += 1 }
                let mid = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                    .first { $0.name == "host_mid" }?.value.flatMap(Int.init)
                if mid != nil { Thread.sleep(forTimeInterval: 0.15) }
                data["items"] = (1...40).map { i -> Object in
                    ["id_str": String(i), "modules": ["module_author": ["name": "作者", "mid": mid ?? 0] as Object,
                         "module_dynamic": ["desc": ["text": "第 \(i) 条内容"]]]]
                }
            }
            let bytes = try! JSONSerialization.data(withJSONObject: ["code": 0, "data": data])
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: bytes)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        guard let url = request.url, let index = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "pn" })?.value.flatMap(Int.init)
        else { return client!.urlProtocol(self, didFailWithError: URLError(.badURL)) }
        Self.lock.withLock { Self.pages.append(index) }
        let rows = (0..<(index == 1 ? 40 : 8)).map { i in
            ["bvid": String(format: "BV%010d", index * 100 + i), "title": "Page \(index) item \(i)"]
        }
        let body = try! JSONSerialization.data(withJSONObject: ["code": 0, "data": ["list": rows, "no_more": index >= 9]])
        let slowPage = index == 2 && CommandLine.arguments.contains("--pull")
        Thread.sleep(forTimeInterval: slowPage ? 0.38 : 0.025)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
}

@main @MainActor struct PagingCheck {
    static func check(_ ok: Bool, _ message: String) throws {
        if !ok { throw ClientError(message) }
    }
    static func host<V: View>(_ view: V) -> NSWindow {
        let frame = NSRect(x: 60, y: 70, width: 1060, height: 740)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        let root = NSHostingView(rootView: view.frame(width: frame.width, height: frame.height))
        root.sizingOptions = []
        window.contentView = root
        window.setContentSize(frame.size)
        window.orderFront(nil)
        root.layoutSubtreeIfNeeded()
        return window
    }
    static func find(_ root: NSView) -> NSScrollView? {
        if let scroll = root as? NSScrollView { return scroll }
        for child in root.subviews {
            if let scroll = find(child) { return scroll }
        }
        return nil
    }
    // Exercise NSScrollView under a real unified toolbar, including a second
    // safe-area bar. Plain titled test windows have no underlap to account for.
    static func toolbar() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PagingFixture.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        for section in [SectionID.home, .hot, .ranking, .subscriptions] {
            let library = Library(api: BiliService(session: session))
            if section == .subscriptions {
                library.account = Profile(name: "测试", avatar: "", mid: 42)
                library.select(section)
            } else {
                library.section = section
                // Searching from the popular tab should mount the results header.
                if section == .hot { library.query = "测试" }
                library.items = (0..<48).map { Video(id: "grid-\($0)", title: "测试 \($0) · 视频标题与封面") }
            }
            let window = NSWindow(contentRect: NSRect(x: 100, y: 80, width: 1060, height: 740),
                                  styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            defer { window.orderOut(nil) }
            let root = NSHostingView(rootView: NavigationSplitView {
                Text("侧栏")
            } detail: {
                Feed(library: library).pointerControls().navigationTitle(library.title)
                    .toolbar { Button("刷新", systemImage: "arrow.clockwise") {} }
            })
            root.sizingOptions = []
            window.toolbar = NSToolbar(identifier: "grid")
            window.contentView = root
            window.orderFront(nil)
            try await Task.sleep(for: .milliseconds(380))
            func descendants(_ view: NSView) -> [NSView] {
                [view] + view.subviews.flatMap(descendants)
            }
            let views = descendants(root)
            guard let sc = views.compactMap({ $0 as? NSScrollView }).first(where: {
                $0.bounds.width > 500 && $0.bounds.height > 400 && $0.documentView != nil
            }), let doc = sc.documentView, let material = views.compactMap({ $0 as? FeedToolbarMaterial.Backdrop }).first else {
                throw ClientError("未找到带工具栏的滚动列表或渐变")
            }
            let bar = root.bounds.height - window.contentLayoutRect.maxY
            let inset = sc.contentInsets.top
            let offset = root.bounds.height - sc.convert(sc.bounds, to: nil).maxY
            let frame = material.convert(material.bounds, to: nil)
            let gap = root.bounds.height - frame.maxY
            print("header", library.title, "scroll top", offset, "toolbar", bar, "inset", inset, "origin", sc.contentView.bounds.minY,
                  "material y", gap, "height", frame.height, "visible", material.visibleRect, "opacity", material.alphaValue)
            try check(material.alphaValue < 0.1, "静止首行被遮挡")
            try check(abs(offset) < 1 && bar > 0, "网格没有延伸到标题栏下方")
            try check(section == .home ? abs(bar - inset) < 1 : inset > bar, "筛选栏或工具栏高度错误")
            try check(abs(sc.contentView.bounds.minY + inset) < 1, "首行被顶栏遮挡")
            sc.contentView.scroll(to: CGPoint(x: 0, y: 124))
            sc.reflectScrolledClipView(sc.contentView)
            try await Task.sleep(for: .milliseconds(210))
            try await verifyMaterial(material, window: window, inset: inset, section: section)
            try check(abs(gap) < 1 && abs(frame.height - inset - 48) < 1 && material.visibleRect.height + 1 >= frame.height,
                      "渐变未覆盖整段顶栏或过渡被裁切")
            if section == .subscriptions { continue }
            try check(abs(doc.frame.width - sc.contentView.bounds.width) < 1, "滚动条变化后网格没有匹配可见宽度")
            let layout = VideoGridLayout(width: sc.contentView.bounds.width,
                minimum: library.columns == 1 ? 180 : library.columns == 2 ? 295 : 231, videos: library.items)
            let y = layout.rows[2] - 16 - inset
            sc.contentView.scroll(to: CGPoint(x: 0, y: y))
            sc.reflectScrolledClipView(sc.contentView)
            try check(library.scrollTarget == library.items[2 * layout.columns].id, "可见首行定位错误")
            let height = doc.frame.height
            library.items.append(contentsOf: (48..<64).map { Video(id: "grid-\($0)", title: "测试 \($0)") })
            try await Task.sleep(for: .milliseconds(150))
            try check(doc.frame.height > height && abs(sc.contentView.bounds.minY - y) < 1, "追加后位置偏移")
            library.scrollTarget = nil
            library.items = Array(library.items.reversed())
            try await Task.sleep(for: .milliseconds(150))
            try check(abs(sc.contentView.bounds.minY + inset) < 1, "刷新后顶栏遮挡首行")
        }
        print("PASS toolbar underlap, filter height, anchor, append and refresh")
    }
    static func grid() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PagingFixture.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let library = Library(api: BiliService(session: session))
        library.select(.hot)
        let window = host(Feed(library: library))
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(450))
        guard let sc = find(window.contentView!), let doc = sc.documentView else { throw ClientError("未显示网格") }
        try check(PagingFixture.requests == [1], "未到边界已翻页")
        let bottom = doc.frame.height - sc.contentView.bounds.height
        func scroll(to y: CGFloat) {
            sc.contentView.scroll(to: CGPoint(x: 0, y: y))
            sc.reflectScrolledClipView(sc.contentView)
        }
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: sc)
        for i in 0..<35 {
            scroll(to: min(bottom + CGFloat(i) * 120, doc.frame.height - sc.contentView.bounds.height))
            try await Task.sleep(for: .milliseconds(9))
        }
        let during = PagingFixture.requests
        NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: sc)
        try await Task.sleep(for: .milliseconds(420))
        print("during", during, "settled", PagingFixture.requests, "edge", bottom, "y", sc.contentView.bounds.minY,
            "new height", doc.frame.height)
        try check(PagingFixture.requests == [1, 2], "一次快速滚动触发多次分页或未翻页")
        try check(abs(sc.contentView.bounds.minY - bottom) < 1 && doc.frame.height > bottom + sc.contentView.bounds.height, "追加后锚点移动")
        scroll(to: doc.frame.height - sc.contentView.bounds.height)
        try await Task.sleep(for: .milliseconds(490))
        try check(PagingFixture.requests == [1, 2, 3], "第二次滚动未正常续页")
        scroll(to: doc.frame.height - sc.contentView.bounds.height)
        scroll(to: 0)
        try await Task.sleep(for: .milliseconds(420))
        try check(PagingFixture.requests == [1, 2, 3] && sc.contentView.bounds.minY == 0, "离开末尾仍请求")
        print("PASS grid burst, short pages, second scroll, reversal, stable anchor")
    }
    static func entityFixtures() throws {
        let icon = "https://example.org/emote?x=1&y=2"
        let quoted = "&#34;#FF7R系列# &#34;的蒂法"
        let reply = Comment.parse([
            "rpid": 1, "content": [
                "message": quoted + "[笑] 01:23 &#x1F602;",
                "emote": ["[笑]": ["url": icon]],
            ],
            "replies": [["rpid": 2, "root": 1, "content": ["message": "&lt;原文&gt; &#39; &amp;#34;"]]],
        ])
        try check(reply.text == "\"#FF7R系列# \"的蒂法[笑] 01:23 😂" && reply.pieces == [
            .text("\""), .link(Comment.Link.topic("#FF7R系列#", body: [:])!), .text(" \"的蒂法"), .sticker(name: "[笑]", url: icon, large: false),
            .text(" "), .timestamp("01:23", 83), .text(" 😂"),
        ] && reply.highlights.first?.text == "<原文> ' &#34;", "评论、表情、时间戳或楼中楼的字符实体解码错误")
        let literal = "<b>R&D</b> &test; &#xD800; &#1114112; &#0; &#-1; &#34 " + icon
        try check(Comment.parse(["content": ["message": literal]]).text == literal, "原文、链接或非法实体被改写")
        let interaction = PostInteraction(["type": 1, "desc": ["rich_text_nodes": [
            ["type": "RICH_TEXT_NODE_TYPE_AT", "orig_text": "甲："], ["text": "&#X4E59; &amp; &quot;丙&quot;"],
        ]]])
        let segment = PostSegment(["desc": ["text": "&#34;" + icon + "&#34;"]], owner: [:], dynamic: "1", basic: [:])
        try check(interaction?.author == "甲" && interaction?.text == "乙 & \"丙\"" &&
                  segment.captionLine?.content == segment.text &&
                  segment.captionLine?.runs.compactMap(\.link).first?.absoluteString == icon,
                  "动态精华评论或带引号的链接解析错误")
        let title = "<em>标题</em>&nbsp;&amp;quot; &#34;"
        try check(Video(["bvid": "BV1234567890", "title": title])?.title == "标题 &quot; \"" &&
                  CatalogArticle.plain(title) == "标题 &quot; \"", "标题没有按单层实体解码")
        print("PASS single-pass entities, Unicode, comment previews, rich links and titles")
    }
    static func commentFixtures() async throws {
        try entityFixtures()
        let badges = Comment.parse(["rpid": 20, "member": [
            "vip": ["vipStatus": 1], "official_verify": ["type": "0"], "level_info": ["current_level": "6"],
            "is_senior_member": 1
        ], "replies": [["rpid": 21, "root": 20, "member": ["official_verify": ["type": 1], "level_info": ["current_level": 0]]]]])
        try check(badges.badges.avatar == .personal && badges.badges.level == .init(value: 6, senior: true)
                  && badges.preview.first?.badges.avatar == .organization
                  && badges.preview.first?.badges.level == .init(value: 0, senior: false), "主评论或回复的认证及等级错误")
        let profile = MemberBadges(["Official": ["type": 1], "level_info": ["current_level": 6, "identity": 2]])
        try check(profile.avatar == .organization && profile.level?.senior == true &&
                  MemberBadges(["official": ["type": 0]]).avatar == .personal &&
                  MemberBadges(["vip": ["status": 1], "official_verify": ["type": -1]]).avatar == .vip &&
                  MemberBadges(["vip": ["vipStatus": 2]]).avatar == .vip &&
                  MemberBadges(["vip": ["status": 1], "official_verify": ["type": 2]]).avatar == nil &&
                  MemberBadges(["level": 7, "vip": ["vipStatus": 0]]) == MemberBadges() &&
                  MemberBadges([:]) == MemberBadges(), "缺省、认证优先级或空间会员等级错误")
        print("PASS verified accounts, VIP fallback, level zero, missing fields and senior flash")
        let member: Object = [
            "fans_detail": ["medal_name": "A&amp;B", "level": 16, "medal_color": 0x345678, "medal_color_name": 0xffffff],
            "pendant": ["image": "//example.org/pendant.png"],
            "user_sailing_v2": ["card_bg": ["image": "//example.org/card.png",
                "fan": ["is_fan": 1, "num_desc": "000123", "num_prefix": "编号", "color": "#ffeecc"]]]
        ]
        let details: Object = ["member": member, "mid": 7, "ctime": 1710000000,
                               "reply_control": ["location": "IP属地：江苏"]]
        let line = Comment.Byline(details, member: member, uploader: 0, now: Date(timeIntervalSince1970: 1710000120))
        try check(line.subtitle(original: false) == "2分钟前 • IP属地：江苏"
                  && line.subtitle(original: true).contains("2024-") && line.exactTime.count == 19 &&
                  line.medal == .init(name: "A&B", level: 16, background: 0x345678, foreground: 0xffffff) &&
                  line.pendant == "https://example.org/pendant.png" && line.card == "https://example.org/card.png" &&
                  line.number == "编号\n000123" && line.numberColor == 0xffeecc, "评论时间、属地、粉丝牌或装扮解析错误")
        let root = Comment.parse(["rpid": 5, "member": member, "replies": [
            ["root": 5, "rpid": 6, "mid": 7, "member": member, "reply_control": ["location": "北京"]]
        ]], uploader: 7)
        try check(root.byline.medal != nil && root.byline.subtitle(original: false).isEmpty &&
                  root.preview.first?.byline.uploader == true && root.preview.first?.byline.medal == nil &&
                  root.preview.first?.byline.location == "IP属地：北京" &&
                  Comment.parse([:]).byline == Comment.Byline(), "UP 身份优先级或缺失元数据处理错误")
        let nested = Comment.parse(["rpid": 8, "member": ["mid": "7", "uname": "作者"]], uploader: 7)
        try check(nested.byline.uploader && nested.authorID == 7, "回复作者仅在 member 中返回时仍应标记 UP")
        print("PASS comment dates, location, fan medal, uploader precedence and decoration")
        let message = "你[笑][笑]好[未知]！[大]🧋"
        let image = "https://example.org/test.png"
        let entry = Comment.parse([
            "rpid": 1, "like": 4,
            "member": ["avatar": "//example.org/test.png", "vip": ["vipStatus": 1, "vipType": 2]],
            "content": [
                "message": message,
                "emote": [
                    "[笑]": ["url": "//example.org/test.png"],
                    "[大]": ["url": image, "meta": ["size": 2]],
                ],
            ],
            "replies": [
                ["rpid": 2, "root": 1, "content": ["message": "子回复"],
                 "member": ["vip": ["vipStatus": 0, "vipType": 2]]],
                ["rpid": 3, "root": 4],
            ],
        ])
        let smile = Comment.Piece.sticker(name: "[笑]", url: image, large: false)
        try check(entry.avatar == image && entry.vip && entry.preview.first?.vip == false, "头像或主评论、子回复的会员状态错误")
        try check(entry.text == message && entry.pieces == [
            .text("你"), smile, smile, .text("好[未知]！"), .sticker(name: "[大]", url: image, large: true),
            .text("🧋")
        ], "行内表情分词或原文错误")
        let state = SheetState()
        try check(state.displayedComments(parent: entry).map(\.id) == [2] && state.page == 0, "子回复预览错误")
        state.sort = 0
        try check(state.displayedComments(parent: entry).isEmpty, "最新排序显示了热门预览")
        state.sort = 2
        state.page = 1
        try check(state.displayedComments(parent: entry).isEmpty, "空回复页显示了旧预览")
        var rows = [entry]
        rows.applyVote(1, like: true, on: true)
        rows.applyVote(1, like: true, on: true)
        try check(rows[0].likes == 5 && rows[0].action == 1, "重复点赞计数")
        rows.applyVote(1, like: false, on: true)
        try check(rows[0].likes == 4 && rows[0].action == 2, "赞切换为踩后计数错误")
        rows.applyVote(1, like: false, on: false)
        try check(rows[0].likes == 4 && rows[0].action == 0, "取消点踩失败")
        print("PASS mixed comments, original text, preview isolation, local vote transitions")

        func reply(_ id: Int, to parent: Int) -> Comment {
            Comment.parse(["rpid": id, "root": 1, "parent": parent])
        }
        let selected = reply(2, to: 1)
        try check(Comment.parse(["rpid": 9, "rcount": 0]).replyLinkTitle() == nil &&
                  Comment.parse(["rpid": 9, "rcount": 7]).replyLinkTitle() == "共7条回复" &&
                  Comment.parse(["rpid": 9, "root": 1, "rcount": 7]).replyLinkTitle() == nil &&
                  entry.highlights.map(\.id) == [2] && entry.replyLinkTitle() == "展开回复", "无回复、已计数和有预览的评论入口错误")
        try check(entry.threadRoot == 1 && selected.threadRoot == 1 && selected.parent == 1, "根楼与父评论混淆")
        state.comments = [selected, reply(4, to: 3), reply(5, to: 1), reply(6, to: 5)]
        try check(state.displayedComments(parent: entry).count == 4, "根楼丢失平铺回复")
        try check(state.displayedComments(parent: selected).isEmpty, "子楼错误混入自身或兄弟楼")
        let library = Library()
        let child = SheetState()
        let next = CommentPageRequest(oid: 42, type: 17, root: 1, sort: 2, page: 2, user: nil)
        _ = child.commentPreview.prepare(key: next) { _ in
            CommentPage(rows: [reply(3, to: 2), reply(4, to: 3)], more: false)
        }
        try await child.fetchComments(42, in: library, type: 17, parent: state.nestedComment(selected))
        try check(child.page == 2 && !child.more && state.page == 1 && child.displayedComments(parent: selected).map(\.id) == [4, 3],
                  "嵌套回复没有复用同根续页、去重或找回先到达的后代")
        let grandchild = SheetState()
        let target = child.nestedComment(reply(3, to: 2))
        try check(target.highlights.isEmpty && target.replyLinkTitle() == nil &&
                  reply(4, to: 3).replyLinkTitle() == nil,
                  "评论详情内的回复不应重复显示展开入口")
        try await grandchild.fetchComments(42, in: library, type: 17, parent: target)
        try check(grandchild.displayedComments(parent: target).map(\.id) == [4] && grandchild.page == 2,
                  "再次展开回复未限定所选分支")
        print("PASS nested comment identity, sibling exclusion, inherited paging and out-of-order descendants")

        let outline = child.displayedComments(parent: selected).threadedReplies()
        try check(outline.map(\.id) == [3, 4] && outline.map(\.depth) == [1, 2],
                  "多页回复未按所在窗口的父子关系重新缩进")
        let mixed = [reply(11, to: 2), reply(8, to: 1), selected, reply(12, to: 11), reply(9, to: 2), reply(10, to: 8)]
        let grouped = mixed.threadedReplies()
        try check(grouped.map(\.id) == [8, 10, 2, 11, 12, 9] && grouped.map(\.depth) == [1, 2, 1, 2, 3, 2],
                  "评论分支未相邻或同层顺序发生变化")
        let orphan = mixed.filter { $0.id != 2 }.threadedReplies()
        try check(orphan.map(\.id) == [11, 12, 8, 10, 9] && orphan.map(\.depth) == [1, 2, 1, 2, 1],
                  "隐藏或尚未载入父评论时丢失子评论")
        let loop = [reply(2, to: 3), reply(3, to: 2), reply(4, to: 4)].threadedReplies()
        try check(loop.map(\.id) == [2, 3, 4], "循环父级导致评论重复或丢失")
        let chain = (2...1001).map { reply($0, to: $0 - 1) }.threadedReplies()
        let typical = ReplyIndent(width: 700, deepest: 14)
        let deep = ReplyIndent(width: 415, deepest: chain.last!.depth)
        try check(typical.guides(14) == 0..<14 && typical.width(14) > typical.width(7) &&
                  chain.last?.depth == 1000 && deep.guides(1000).last == 999 &&
                  deep.guides(1000).count > 6 && 415 - deep.width(1000) >= 232,
                  "深层回复未保留实际层级或缩进超出限制")
        print("PASS thread indentation, sibling order, missing parents, cycles and bounded deep guides")
    }

    // Use the real video comment pane with the current session, without
    // starting playback, writing watch history or posting a comment.
    static func publicComments() async throws {
        let library = Library()
        let player = library.player
        await BiliService.shared.useWebSession(await library.webStore.httpCookieStore.allCookies())
        guard let account = try await BiliService.shared.account() else { throw ClientError("未登录") }
        let fast = CommandLine.arguments.contains("--fast")
        if fast {
            library.account = account
            library.select(.home)
            let feed = host(Feed(library: library))
            defer { feed.orderOut(nil) }
            let deadline = CACurrentMediaTime() + 8
            while library.loading && CACurrentMediaTime() < deadline { try await Task.sleep(for: .milliseconds(20)) }
            try await Task.sleep(for: .milliseconds(240))
            guard let grid = find(feed.contentView!), !library.items.isEmpty else { throw ClientError(library.error ?? "推荐网格未就绪") }
            try await fastScroll("recommendations", in: grid, count: { library.items.count }, error: { library.error })
            try check(Set(library.items.map(\.id)).count == library.items.count, "推荐重复")
        }
        let detail = try await BiliService.shared.detail("BV1YRxn6jE6e")
        player.video = detail.video
        player.detail = detail
        let commentOpen = CACurrentMediaTime()
        player.prepareInitialComments(detail.aid)
        let window = host(WatchView(library: library, player: player))
        defer { window.orderOut(nil) }
        func waitForPage(after count: Int) async throws {
            let until = Date().addingTimeInterval(8)
            while Date() < until, player.comments.count <= count, player.commentError == nil {
                try await Task.sleep(for: .milliseconds(5))
            }
            if let error = player.commentError { throw ClientError(error) }
            if count == 0 { print("first page model ms", Int((CACurrentMediaTime() - commentOpen) * 1000)) }
            try await Task.sleep(for: .milliseconds(460))
            try check(player.comments.count > count, "未收到下一页评论")
        }
        try await waitForPage(after: 0)
        let prefetched = player.comments.map(\.id)
        try check(player.panel == .related && !player.fetchingComments && player.prepareComments() == nil,
                  "推荐可见时评论预读超过首页")
        player.panel = .comments
        try await Task.sleep(for: .milliseconds(440))
        try check(player.comments.map(\.id) == prefetched, "打开评论未复用预读页")
        print("PASS warmed first page reused when opening comments")
        func collect(_ view: NSView) -> [NSScrollView] {
            let children = view.subviews.flatMap(collect)
            if let scroll = view as? NSScrollView { return [scroll] + children }
            return children
        }
        guard let sc = collect(window.contentView!).max(by: {
            ($0.documentView?.bounds.height ?? 0) < ($1.documentView?.bounds.height ?? 0)
        }), let doc = sc.documentView else { throw ClientError("未找到评论区") }
        let initial = player.comments.map(\.id)
        print("public first page", initial.count, "height", doc.frame.height)
        try check(player.moreComments && doc.frame.height > sc.contentView.bounds.height, "公开评论不足两页")
        if fast || CommandLine.arguments.contains("--fast-comments") {
            try await fastScroll("comments", in: sc, count: { player.comments.count }, error: { player.commentError })
            let result = player.comments.map(\.id)
            try check(result.starts(with: initial) && Set(result).count == result.count && result.count <= initial.count + 60,
                "连续下滑评论重复或超量追加")
            return
        }
        for _ in 0..<10 {
            sc.contentView.scroll(to: CGPoint(x: 0, y: doc.frame.height - sc.contentView.bounds.height))
            sc.reflectScrolledClipView(sc.contentView)
            try await Task.sleep(for: .milliseconds(15))
        }
        let y = sc.contentView.bounds.minY
        let height = doc.frame.height
        try await waitForPage(after: initial.count)
        let result = player.comments.map(\.id)
        print("public next page", result.count, "y", y, sc.contentView.bounds.minY, "height", height, doc.frame.height)
        try check(result.starts(with: initial) && Set(result).count == result.count && result.count <= initial.count + 20,
            "评论重复或一次滚动追加多页")
        try check(doc.frame.height > height && abs(sc.contentView.bounds.minY - y) < 2, "评论追加后位置有偏移")
        print("PASS public video comments")
        if let parent = player.comments.first(where: { $0.replies > 2 }) {
            let state = SheetState()
            let start = CACurrentMediaTime()
            let count = state.displayedComments(parent: parent).count
            print("thread preview ms", Int((CACurrentMediaTime() - start) * 1000), "rows", count)
            try await state.fetchComments(detail.aid, in: library, parent: parent)
            try check(state.page == 1 && state.displayedComments(parent: parent).count == state.comments.count,
                "预览未被真实回复页替换")
            print("thread first model ms", Int((CACurrentMediaTime() - start) * 1000), "rows", state.comments.count)
        }
        let urls = player.comments.flatMap(\.pieces).compactMap { piece -> String? in
            if case let .sticker(_, url, _) = piece { return url }
            return nil
        }
        if let url = urls.first {
            let bitmap = try await ImageStore.shared.loadBitmap(url, width: 96)
            print("stickers", urls.count, "unique", Set(urls).count, "first bitmap", bitmap.width, "x", bitmap.height)
        }
    }
    static func main() async {
        _ = NSApplication.shared
        let taps = CommandLine.arguments.contains("--dynamic-taps")
        let profile = CommandLine.arguments.contains("--space")
        let discussion = CommandLine.arguments.contains("--discussion")
        let threadScroll = CommandLine.arguments.contains("--thread-scroll")
        if threadScroll { NSApp.setActivationPolicy(.accessory) }
        let labels = CommandLine.arguments.contains("--video-labels")
        if taps || profile || discussion || labels || threadScroll || CommandLine.arguments.contains("--scroll-hit") {
            Task { @MainActor in
                do {
                    if labels { try await videoLabels() }
                    else if threadScroll { try await measureThread() }
                    else if discussion { try await discussionWindows() }
                    else if profile { try await space() }
                    else if taps { try await dynamicTaps() }
                    else { try await scrollHit() }
                    exit(0)
                } catch {
                    print("FAIL", error.localizedDescription)
                    exit(1)
                }
            }
            NSApp.run()
            return
        }
        NSApp.finishLaunching()
        do {
            if let i = CommandLine.arguments.firstIndex(of: "--public-thread"),
               let oid = CommandLine.arguments.dropFirst(i + 1).first.flatMap(Int.init) {
                try await publicThread(oid)
                return
            }
            if CommandLine.arguments.contains("--dynamic-scroll") {
                try await dynamicScroll()
                return
            }
            if CommandLine.arguments.contains("--toolbar") {
                try await toolbar()
                return
            }
            if CommandLine.arguments.contains("--continuous") {
                try await continuous()
                return
            }
            if CommandLine.arguments.contains("--public-feed") {
                try await measurePage(flick: false, online: true)
                return
            }
            if CommandLine.arguments.contains("--predictive") {
                try await predictive()
                return
            }
            if CommandLine.arguments.contains("--comment-fixtures") {
                try await commentFixtures()
                return
            }
            if CommandLine.arguments.contains("--signed-in") {
                try await commentFixtures()
                try await publicComments()
                return
            }
            try await grid()
            try await triggers()
            for list in [true, false] {
                try await panel(list)
                try await panel(list, short: true)
            }
        } catch {
            print("FAIL", error.localizedDescription)
            exit(1)
        }
    }
}

@MainActor private final class PageRows: ObservableObject {
    @Published var count: Int
    @Published var busy = false
    var calls = 0
    init(_ count: Int) { self.count = count }
    func fetch() {
        calls += 1
        busy = true
        Task {
            do { try await Task.sleep(for: .milliseconds(35)) } catch { return }
            count += 3
            busy = false
        }
    }
}

private struct PagingPanel: View {
    @ObservedObject var rows: PageRows
    let list: Bool
    var body: some View {
        Group {
            if list {
                List(0..<rows.count, id: \.self) { i in Text("Row \(i)").frame(height: 48) }
            } else {
                ScrollView { LazyVStack { ForEach(0..<rows.count, id: \.self) { i in Text("Row \(i)").frame(height: 48) } } }
            }
        }.automaticPaging(id: "sample", more: true, busy: rows.busy, error: nil) { rows.fetch() }
    }
}

extension PagingCheck {
    static func panel(_ list: Bool, short: Bool = false) async throws {
        let rows = PageRows(short ? 2 : 40)
        let window = host(PagingPanel(rows: rows, list: list))
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(450))
        guard let sc = find(window.contentView!), let doc = sc.documentView else { throw ClientError("找不到滚动容器") }
        let label = list ? "List" : "ScrollView"
        if short {
            print("underfilled", label, rows.calls)
            try check(rows.calls == 1, "不足一屏时未补齐或连续请求")
            return
        }
        try check(rows.calls == 0, "未滚动时触发")
        func burst(_ ticks: Int) async throws -> CGFloat {
            for _ in 0..<ticks {
                let y = max(0, doc.frame.height - sc.contentView.bounds.height)
                sc.contentView.scroll(to: CGPoint(x: 0, y: y))
                sc.reflectScrolledClipView(sc.contentView)
                try await Task.sleep(for: .milliseconds(10))
            }
            return sc.contentView.bounds.minY
        }
        for index in 1...2 {
            // First stop at the boundary, then hold through a fast response.
            // Neither motion should trigger a second request on its own.
            let y = try await burst(index == 1 ? 10 : 45)
            try await Task.sleep(for: .milliseconds(500))
            print(label, "gesture", index, "calls", rows.calls, "y", y, sc.contentView.bounds.minY)
            try check(rows.calls == index, "重复加载或没有续页 " + label)
            try check(abs(y - sc.contentView.bounds.minY) < 1, "分页后跳动 " + label)
        }
    }

    static func triggers() async throws {
        let gate = PageTrigger()
        var count = 0
        func move(_ y: CGFloat, _ edge: VerticalEdge = .bottom, ready: Bool = true) {
            gate.update(PageViewport(y: y, content: 1200, height: 400), edge: edge, ready: ready) { count += 1 }
        }
        move(0, .top)
        move(800, .top)
        try await Task.sleep(for: .milliseconds(400))
        try check(count == 0, "打开会话时误触发旧消息")
        move(10, .top)
        try await Task.sleep(for: .milliseconds(400))
        try check(count == 1, "滚到顶部未加载旧消息")
        move(700)
        move(800, ready: false)
        try await Task.sleep(for: .milliseconds(400))
        try check(count == 1, "加载中仍触发")
        move(750)
        move(800)
        gate.reset()
        try await Task.sleep(for: .milliseconds(400))
        try check(count == 1, "已离开页面仍触发")
        print("PASS top edge, busy gate and cancellation")
    }
}

extension PagingCheck {
    private static func verifyMaterial(_ view: FeedToolbarMaterial.Backdrop, window: NSWindow,
                                       inset: CGFloat, section: SectionID) async throws {
        if let directory = ProcessInfo.processInfo.environment["PILI_TOOLBAR_CAPTURE"] {
            let capture = Process()
            capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            capture.arguments = ["-x", "-o", "-l\(window.windowNumber)", directory + "/toolbar-\(section).png"]
            try capture.run()
            while capture.isRunning { try await Task.sleep(for: .milliseconds(20)) }
            try check(capture.terminationStatus == 0, "窗口截取失败")
        }
        guard let mask = view.maskImage else { throw ClientError("缺少顶栏渐变") }
        try check(mask.size.height == view.bounds.height && mask.capInsets.bottom == 0, "蒙版没有按实际高度绘制")
        let height = Int(view.bounds.height.rounded())
        let size = NSSize(width: 4, height: height)
        let raster = NSImage(size: size, flipped: false) { rect in
            mask.draw(in: rect, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
            return true
        }
        guard let data = raster.tiffRepresentation, let bitmap = NSBitmapImageRep(data: data) else {
            throw ClientError("无法读取渐变")
        }
        let alpha = (0..<bitmap.pixelsHigh).map { bitmap.colorAt(x: 1, y: $0)!.alphaComponent }
        let edge = Int(inset / view.bounds.height * CGFloat(alpha.count))
        let step = zip(alpha, alpha.dropFirst()).map { abs($0 - $1) }.max()!
        print("alpha", section.rawValue, "view", view.alphaValue, "edge", alpha[edge],
              "end", alpha.last!, "max step", step, "separator", window.titlebarSeparatorStyle.rawValue)
        try check(view.alphaValue == 1 && window.titlebarSeparatorStyle == .none, "滚动后渐变未显示或仍有分隔线")
        try check(alpha[edge] > 0.85 && alpha.last! < 0.02 && step < 0.05, "栏底过淡或存在硬边")
    }
}
