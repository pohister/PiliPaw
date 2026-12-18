import Foundation

private final class PageFixture: URLProtocol {
    static let lock = NSLock()
    private static var calls = [String: Int]()
    static func count(_ path: String) -> Int { lock.withLock { calls[path, default: 0] } }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        Self.lock.withLock { Self.calls[url.path, default: 0] += 1 }
        // Give readers time to overlap while only the in-process test transport waits.
        Thread.sleep(forTimeInterval: 0.05)
        let response: String
        switch url.path {
        case "/x/player/online/total":
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let cid = query.first { $0.name == "cid" }?.value
            if !query.contains(URLQueryItem(name: "aid", value: "7")) {
                response = #"{"code":-400}"#
            } else if cid == "8" {
                response = #"{"code":0,"data":{"total":"1.2万+","count":"210","show_switch":{"total":true}}}"#
            } else if cid == "9" {
                response = #"{"code":0,"data":{"total":36,"count":"13"}}"#
            } else {
                response = #"{"code":0,"data":{"total":"299","show_switch":{"total":false}}}"#
            }
        case "/x/web-interface/archive/like/triple":
            response = #"{"code":0,"data":{"like":true,"fav":true,"coin":true,"multiply":2}}"#
        case "/pgc/season/episode/like/triple":
            response = #"{"code":0,"result":{"like":1,"favorite":1,"coin":1,"coin_number":2}}"#
        case "/x/web-interface/share/add":
            response = #"{"code":0,"data":412}"#
        case "/x/web-interface/archive/relation":
            response = #"{"code":0,"data":{"like":true,"favorite":true,"coin":2}}"#
        case "/x/relation/relations":
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
            response = query?.contains(URLQueryItem(name: "fids", value: "13,14,15,16")) == true
                ? #"{"code":0,"data":{"14":{"attribute":2},"15":{"attribute":6},"16":{"attribute":128}}}"#
                : #"{"code":-1,"message":"unexpected team"}"#
        case "/x/web-interface/view" where url.query?.contains("BV0000000008") == true:
            response = #"{"code":0,"data":{"aid":8,"bvid":"BV0000000008","title":"沿着山脊前行","pages":[{"cid":12,"part":"正片","duration":230}]}}"#
        case "/x/web-interface/view" where url.query?.contains("BV0000000009") == true:
            response = """
                {"code":0,"data":{"aid":9,"bvid":"BV0000000009","title":"合作稿件","owner":{"mid":13,"name":"作者"},
                  "pages":[{"cid":10,"page":1,"part":"正片","duration":60}],
                  "staff":[{"mid":13,"name":"作者","title":"导演","official":{"type":0}},
                    {"mid":14,"name":"摄影师","title":"摄影","vip":{"status":1,"type":2}},
                    {"mid":15,"name":"工作室","title":"剪辑","official":{"type":1}},
                    {"mid":16,"name":"后期"},{"mid":42,"name":"我"},{"mid":14,"name":"重复"},{"mid":0}]}}
                """
        case "/x/web-interface/view":
            response = #"{"code":0,"data":{"aid":7,"bvid":"BV0000000007","title":"样例稿件","pubdate":1700000000,"pages":[{"cid":8,"page":1,"part":"第一集","duration":60}],"stat":{"view":120003,"like":8647,"reply":360,"favorite":52,"share":411,"coin":400}}}"#
        case "/x/web-interface/wbi/index/top/feed/rcmd":
            let number = Self.count(url.path)
            response = """
                {"code":0,"data":{"item":[{"goto":"av","bvid":"BV000000000\(number)","title":"批次\(number)","cid":\(number),"aid":\(number)}]}}
                """
        case "/x/web-interface/history/cursor":
            let offset = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "max" })?.value
            let rows: [(Int, String)]
            switch offset {
            case "10": rows = [(3, "tail")]
            case "20": rows = [(4, "last")]
            case nil where Self.count(url.path) > 4: rows = [(4, "rewatched"), (5, "new")]
            default: rows = Self.count(url.path) == 1 ? [(1, "original"), (2, "old")] : [(5, "new"), (1, "changed")]
            }
            let more = offset == "20" ? 0 : offset == "10" ? 20 : 10
            let history: Object = ["cursor": ["max": more, "view_at": more, "business": "archive"],
                "list": rows.map { ["bvid": String(format: "BV%010d", $0.0), "title": $0.1] }]
            response = String(data: try! JSONSerialization.data(withJSONObject: ["code":0, "data":history]), encoding:.utf8)!
        case "/x/polymer/web-dynamic/v1/feed/all":
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
            if !query.contains(URLQueryItem(name: "type", value: "all")) {
                response = #"{"code":-1,"message":"expected mixed feed"}"#
            } else if query.contains(URLQueryItem(name: "offset", value: "next")) {
                response = """
                    {"code":0,"data":{"has_more":false,"items":[
                      {"id_str":"b"},
                      {"id_str":"c","modules":{"module_dynamic":{"desc":{"text":"分享"}}},
                        "orig":{"id_str":"z","modules":{"module_author":{"name":"作者"},
                          "module_dynamic":{"major":{"draw":{"items":[{"src":"//test.invalid/img"}]}}}}}},
                      {"id_str":"d","modules":{"module_dynamic":{"major":{"pgc":{"epid":98,"title":"剧集"}}}}},
                      {"id_str":"e","modules":{"module_dynamic":{"major":{"live":{"id":123,"title":"直播"}}}}}
                    ]}}
                    """
            } else {
                response = """
                    {"code":0,"data":{"has_more":true,"offset":"next","items":[
                      {"id_str":"a","modules":{"module_stat":{"like":{"status":true,"count":12345},
                        "forward":{"count":"7"},"comment":{"count":0}},
                        "module_dynamic":{"major":{"archive":{"bvid":"BV1YRxn6jE6e","title":"视频"}}}}},
                      {"id_str":"b","modules":{"module_dynamic":{"major":{"opus":{
                        "summary":{"text":"图文"},"pics":[{"url":"//test.invalid/opus"}]}}}}}
                    ]}}
                    """
            }
        case "/x/polymer/web-dynamic/v1/detail":
            if url.query?.contains("id=11") == true {
                response = """
                    {"code":0,"data":{"item":{"id_str":"11",
                      "modules":{"module_author":{"mid":1,"vip":{"status":1,"type":2}},"module_dynamic":{"desc":{"text":"转发附言"}}},
                      "orig":{"id_str":"12","modules":{"module_author":{"mid":2},
                        "module_dynamic":{"major":{"opus":{"summary":{"text":"摘要"}}}}}}}}}
                    """
            } else {
                response = #"{"code":0,"data":{"item":{"id_str":"13","modules":{"module_dynamic":{"major":{"opus":{"title":"专栏"}}}}}}}"#
            }
        case "/x/polymer/web-dynamic/v1/opus/detail":
            if url.query?.contains("id=12") == true {
                response = """
                    {"code":0,"data":{"item":{"id_str":"12","modules":[
                      {"module_author":{"mid":2}},{"module_title":{"text":"原标题"}},
                      {"module_top":{"display":{"album":{"pics":[{"url":"//i0.hdslb.com/a.jpg","width":400,"height":200},
                        {"url":"//i0.hdslb.com/b.jpg"}]}}}},
                      {"module_content":{"paragraphs":[{"text":{"nodes":[{"word":{"words":"完整正文"}}]}},
                        {"pic":{"pics":[{"url":"https://i0.hdslb.com/b.jpg"}]}}]}}
                    ]}}}
                    """
            } else {
                response = #"{"code":0,"data":{"fallback":{"type":2,"id":20}}}"#
            }
        case "/x/article/view":
            response = #"{"code":0,"data":{"title":"专栏","content":"<p>专栏全文</p>"}}"#
        case "/x/web-interface/nav":
            response = #"{"code":0,"data":{"wbi_img":{"img_url":"https://test.invalid/12345678123456781234567812345678.png","sub_url":"https://test.invalid/12345678123456781234567812345678.png"}}}"#
        case "/x/web-interface/wbi/search/type":
            response = #"{"code":0,"data":{"result":[{"bvid":"BV1YRxn6jE6e","title":"搜索"}]}}"#
        case "/x/player/wbi/v2":
            response = """
                {"code":0,"data":{"subtitle":{"subtitles":[
                  {"lan":"zh","lan_doc":"中文","subtitle_url":"//test.invalid/cc"},
                  {"lan":"zh","lan_doc":"中文","subtitle_url":"https://test.invalid/cc"},
                  {"lan":"zh","lan_doc":"中文","type":1,"subtitle_url":"//test.invalid/ai"},
                  {"lan":"ai-zh","lan_doc":"中文","ai_type":1,"subtitle_url":"//test.invalid/tr"},
                  {"lan":"zh-Hans","lan_doc":"中文","subtitle_url":"//test.invalid/hans"},
                  {"lan":"zh-Hant","lan_doc":"中文","subtitle_url":"//test.invalid/hant"},
                  {"lan":"en","lan_doc":"English","subtitle_url":"//test.invalid/en1"},
                  {"lan":"en","lan_doc":"English","subtitle_url":"//test.invalid/en2"}
                ]}}}
                """
        case "/cc", "/ai":
            response = #"{"body":[{"from":0,"to":1.5,"content":"\#(url.lastPathComponent)"}]}"#
        default:
            response = #"{"code":0,"data":{"no_more":true,"list":[{"bvid":"BV1YRxn6jE6e","title":"Fixture","cid":33,"aid":20}]}}"#
        }
        client?.urlProtocol(
            self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(response.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

enum LoadingCheck {
    @MainActor private static func wait(_ library: Library) async throws {
        let end = Date().addingTimeInterval(10)
        while (library.loading || library.refreshing) && Date() < end { try await Task.sleep(for: .milliseconds(10)) }
        try ContractCheck.check(!library.loading && !library.refreshing && library.error == nil && library.following?.error == nil, "页面加载失败")
    }

    @MainActor static func votes() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PageFixture.self]
        for (name, value) in ["SESSDATA": "fixture", "bili_jct": "fixture", "DedeUserID": "42"] {
            config.httpCookieStorage?.setCookie(HTTPCookie(properties: [
                .name: name, .value: value, .domain: ".bilibili.com", .path: "/", .secure: "TRUE",
            ])!)
        }
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let api = BiliService(session: session)
        let library = Library(api: api)
        library.account = Profile(name: "Fixture", avatar: "", mid: 42)
        let player = library.idlePlayer
        let other = Playback(api: api)
        let detail = try await api.detail("BV0000000007")
        let counts = VideoCounts(likes: 8647, comments: 360, coins: 400, favorites: 52, shares: 411, views: 120003)
        try ContractCheck.check(detail.counts == counts && detail.published == 1700000000, "投稿时间或互动数解析错误")
        let first = try await api.watchingNow(aid: 7, cid: 8)
        let second = try await api.watchingNow(aid: 7, cid: 9)
        let hidden = try await api.watchingNow(aid: 7, cid: 10)
        try ContractCheck.check(first == "1.2万+" && second == "36" && hidden == nil, "在线总数、分 P 或隐藏状态错误")
        for item in [player, other] {
            item.detail = detail
            item.part = Part(id: 8, name: "", duration: 60, aid: 7)
            item.comments = [Comment(id: 5, author: "A", avatar: "", vip: false, text: "测试", likes: 3)]
        }
        if CommandLine.arguments.contains("--pointer") {
            try await checkPointer(library, api: api)
            if CommandLine.arguments.contains("--bullet-send") {
                try ContractCheck.check(PageFixture.count("/x/v2/dm/post") == 1, "模拟投稿次数错误")
            }
            return
        }
        library.presentation.open(Workspace(.playback(other.video, nil), player: other), library: library)
        func wait(_ predicate: () -> Bool) async throws {
            let deadline = Date().addingTimeInterval(3)
            while !predicate() && Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
            try ContractCheck.check(predicate(), library.notice ?? "点赞请求超时")
        }
        let team = try await api.detail("BV0000000009")
        try ContractCheck.check(detail.creators.isEmpty && team.creators.map(\.id) == [13,14,15,16,42] &&
            team.creators[0].role == "导演" && team.creators[0].badge == .personal &&
            team.creators[1].vip && team.creators[2].badge == .organization, "创作团队信息或排序错误")
        other.video = team.video
        other.detail = team
        other.user = 42
        try await wait { other.followedCreators == [14,15] }
        _ = try await library.submitInteraction(.follow(16, 1), user: 42)
        _ = try await library.submitInteraction(.follow(14, 2), user: 42)
        try ContractCheck.check(other.followedCreators == [15,16] && PageFixture.count("/x/relation/relations") == 1,
                                "团队关注状态不同步或重复查询")
        other.user = nil
        try ContractCheck.check(other.followedCreators == nil, "退出登录后残留团队关注状态")
        other.video = detail.video
        other.detail = detail
        print("PASS creator team parsing, batch relations, follow, unfollow and logout")
        for on in [true, false] {
            let (_, video) = try Interaction.like(7, on).payload(user: 42)
            let (_, comment) = try Interaction.replyVote(7, 5, true, on).payload(user: 42)
            let (_, bullet) = try Interaction.dmLike(8, "6", on).payload(user: 42)
            let post = try PostChange.likeBody("9", on)
            let dynamic = try JSONSerialization.jsonObject(with: post) as! Object
            try ContractCheck.check(video["like"] == (on ? "1" : "2") && comment["action"] == (on ? "1" : "0")
                && bullet["op"] == (on ? "1" : "2") && dynamic.int("up") == (on ? 1 : 2), "取消赞参数错误")
            library.vote(.video(7), current: player.engagement.liked ? 1 : 0)
            try await wait { player.engagement.liked == on && other.engagement.liked == on }
            try ContractCheck.check([player,other].allSatisfy { $0.detail?.counts.likes == (on ? 8648 : 8647) }, "点赞数未同步")
        }

        library.vote(.video(7), current: 0)
        try await wait { PageFixture.count("/x/web-interface/archive/like") == 3 }
        library.vote(.video(7), current: 0) // the first response is still pending
        try await wait { PageFixture.count("/x/web-interface/archive/like") == 4 && !player.engagement.liked }
        try ContractCheck.check(!other.engagement.liked && PageFixture.count("/x/web-interface/archive/relation") == 0,
                                "重复请求旧状态或取消点赞不同步")
        print("PASS video toggles and in-flight reversal across playback windows, web request codes")
        _ = try await library.submitInteraction(.favorite([7], [11], []), user: 42, favorited: true)
        _ = try await library.submitInteraction(.favorite([7], [12], [11]), user: 42, favorited: true)
        try ContractCheck.check([player,other].allSatisfy { $0.detail?.counts.favorites == 53 }, "移动收藏夹时重复计数")
        _ = try await library.submitInteraction(.favorite([7], [], [12]), user: 42, favorited: false)
        try ContractCheck.check([player,other].allSatisfy { $0.detail?.counts == counts }, "取消收藏时未恢复计数")
        _ = try await library.submitInteraction(.triple(7), user: 42)
        library.completedShare(7)
        try await wait { player.detail?.counts.shares == 412 && other.detail?.counts.shares == 412 }
        let updated = VideoCounts(likes: 8648, comments: 360, coins: 402, favorites: 53, shares: 412, views: 120003)
        try ContractCheck.check([player,other].allSatisfy { $0.hasTriple && $0.detail?.counts == updated }, "三连或分享未同步")
        other.part?.episode = 101
        other.engagement = Engagement()
        other.detail?.counts = counts
        _ = try await library.submitInteraction(.coin(7, 1), user: 42)
        try ContractCheck.check(other.detail?.counts.coins == 401, "未更新投币数")
        _ = try await library.submitInteraction(.episodeTriple(101), user: 42)
        try ContractCheck.check(other.hasTriple && other.detail?.counts.coins == 402, "番剧应按现有硬币数计算差额")
        print("PASS publication date, like, moving folders, coin, UGC/episode triples and share receipt")
        let keep = other.comments
        library.refreshComments(for: 7, delta: 1)
        try ContractCheck.check(other.detail?.counts.comments == 361, "新增评论计数错误")
        library.refreshComments(for: 7, delta: -1)
        try ContractCheck.check(other.detail?.counts.comments == 360, "删除评论计数错误")
        other.comments = keep
        let unrelatedCounts = player.detail?.counts
        player.part?.aid = 20
        other.user = 42
        other.video = detail.video
        other.part?.episode = nil
        other.engagement.favorite = false
        _ = try await library.submitInteraction(.favorite([7], [], [11]), user: 42)
        try await wait { other.detail?.counts == counts && other.engagement.favorite && PageFixture.count("/x/web-interface/archive/relation") == 1 }
        try ContractCheck.check(player.detail?.counts == unrelatedCounts,
                                "移出一个收藏夹时误清除全部收藏，或更新了另一稿件")
        player.part?.aid = 7
        print("PASS comment count changes and archive status after removal from one of several folders")
        let post = PostModel()
        post.items = [Post(["id_str": "9", "modules": ["module_stat": ["like": ["count": 5, "status": 0]]]])!]
        let changes = PostModel.likeChanges.sink { change in
            if change.library === library { post.applyLike(change.id, liked: change.liked) }
        }
        defer { changes.cancel() }
        library.vote(.post("9"), current: 0)
        try await wait { PageFixture.count("/x/dynamic/feed/dyn/thumb") == 1 }
        library.vote(.post("9"), current: 0)
        try await wait { PageFixture.count("/x/dynamic/feed/dyn/thumb") == 2 && !post.items[0].liked }
        try ContractCheck.check(post.items[0].likeCount == 5, "动态取消赞没有恢复原计数")
        print("PASS dynamic post like and in-flight undo, synchronized count")
        let thread = SheetState(parent: player.comments[0])
        let sub = library.commentVotes.sink { vote in
            if vote.type == 1 && vote.oid == 7 { thread.applyVote(vote) }
        }
        defer { sub.cancel() }
        for (positive, expected) in [(true, 1), (true, 0), (true, 1), (false, 2), (false, 0)] {
            library.vote(.comment(type: 1, oid: 7, id: 5), current: player.comments[0].action, like: positive)
            try await wait { player.comments[0].action == expected }
            try ContractCheck.check(other.comments[0].action == expected && thread.parent?.action == expected
                && thread.parent?.likes == (expected == 1 ? 4 : 3), "跨窗口评论计数不同步")
        }
        for on in [true, false] {
            library.vote(.bullet(cid: 8, id: "6"), current: library.likedBullets.contains("6") ? 1 : 0)
            try await wait { library.likedBullets.contains("6") == on }
        }
        print("PASS comment like, unlike, dislike and undo in two players and thread; barrage like and unlike")
    }

    @MainActor static func following() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PageFixture.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let lib = Library(api: BiliService(session: session))
        lib.select(.subscriptions)
        try ContractCheck.check(lib.following == nil && !lib.loading, "未登录时请求关注动态")
        lib.select(.saved)
        lib.account = Profile(name: "Fixture", avatar: "", mid: 42)
        let path = "/x/polymer/web-dynamic/v1/feed/all"
        let initial = PageFixture.count(path)
        lib.prepareFollowing()
        lib.prepareFollowing()
        try await Task.sleep(for: .milliseconds(100))
        try ContractCheck.check(PageFixture.count(path) == initial + 1 && lib.following == nil && !lib.loading,
                                "预取首屏重复发出请求或影响当前栏目")
        lib.select(.subscriptions)
        try await wait(lib)
        try ContractCheck.check(PageFixture.count(path) == initial + 1, "切入动态未复用已读首屏")
        guard let posts = lib.following else { throw ClientError("未进入关注动态") }
        try ContractCheck.check(
            posts.items.map(\.id) == ["a", "b"] && posts.items.first?.video?.id == "BV1YRxn6jE6e"
                && posts.items.last?.text == "图文" && posts.items.last?.pictures == ["https://test.invalid/opus"],
            "混合首页缺少视频或图文")
        let first = posts.items[0]
        try ContractCheck.check(first.liked && first.likeCount == 12345 && first.forwardCount == 7
            && first.commentCount == 0 && posts.items[1].likeCount == 0, "动态互动数量或初始点赞状态错误")
        posts.applyLike("a", liked: false)
        posts.applyLike("a", liked: false)
        try ContractCheck.check(!posts.items[0].liked && posts.items[0].likeCount == 12344, "重复取消赞多扣计数")
        posts.applyLike("a", liked: true)
        posts.applyLike("a", liked: true)
        try ContractCheck.check(posts.items[0].liked && posts.items[0].likeCount == 12345
            && posts.items[0].forwardCount == 7 && posts.items[1].likeCount == 0, "点赞计数或行隔离错误")
        print("PASS dynamic stat counts and idempotent like updates")
        let preview = posts.prepareFeed(mid: nil)
        try ContractCheck.check(preview != nil && preview === posts.prepareFeed(mid: nil) && posts.items.count == 2,
                                "动态预测续页重复或提前插入")
        await posts.load(mid: nil, reset: false)
        try ContractCheck.check(PageFixture.count(path) == initial + 2, "预测的下一页被重复读取")
        print("PASS following hover and pagination share reads, no insertion before selection or commit")
        try ContractCheck.check(
            posts.items.map(\.id) == ["a", "b", "c", "d", "e"] && !posts.more
                && posts.items[2].originalAuthor == "作者" && posts.items[2].pictures == ["https://test.invalid/img"]
                && posts.items[3].video?.requestedEpisode == 98 && posts.items[4].video?.id == "live:123",
            "续页、去重、转发或媒体内容有误")
        posts.visiblePost = "c"
        lib.select(.saved)
        lib.prepareFollowing()
        try await Task.sleep(for: .milliseconds(100))
        try ContractCheck.check(PageFixture.count(path) == initial + 3 && posts.visiblePost == "c"
                                && posts.items.count == 5, "预读覆盖了已缓存的动态")
        lib.select(.subscriptions)
        try ContractCheck.check(lib.following === posts && posts.items.count == 5 && posts.visiblePost == "c",
            "返回关注动态未即时恢复")
        try await wait(lib)
        try ContractCheck.check(posts.items.count == 5 && !posts.more && PageFixture.count(path) == initial + 3,
                                "返回动态丢失已加载的后续页或重复请求")
        print("PASS cached timeline stages one head read and keeps its anchor and tail")
        lib.reload()
        try await wait(lib)
        try ContractCheck.check(lib.following === posts && posts.items.map(\.id) == ["a", "b"], "刷新没有重置游标")
        lib.search = "搜索"
        lib.submit()
        try await wait(lib)
        try ContractCheck.check(lib.following == nil && lib.items.first?.title == "搜索", "视频搜索被动态拦截")
        lib.select(.subscriptions)
        try await wait(lib)
        try ContractCheck.check(lib.following === posts && posts.items.count == 2 && lib.items.isEmpty, "搜索后回切失败")
        lib.account = Profile(name: "Other", avatar: "", mid: 24)
        try ContractCheck.check(lib.following == nil, "跨账号保留动态")
        lib.reload()
        lib.select(.hot)
        try await wait(lib)
        try ContractCheck.check(lib.following == nil && lib.items.first?.title == "Fixture", "切换页面时旧动态回写")
        print("PASS following feed login, mixed media, paging, dedup, refresh, search, navigation and account isolation")

        let detail = PostModel(api: BiliService(session: session))
        detail.initialID = "11"
        await detail.load(mid: nil, reset: true)
        guard detail.items.first?.segment.author.vip == true, let reading = detail.fullBody, reading.dynamic == "11",
            reading.originalStart == 1, reading.body.count == 5, case .paragraph("转发附言") = reading.body[0],
            case .heading("原标题") = reading.body[1], case .image("https://i0.hdslb.com/a.jpg") = reading.body[2],
            case .paragraph("完整正文") = reading.body[3], case .image("https://i0.hdslb.com/b.jpg") = reading.body[4],
            reading.aspectRatios["https://i0.hdslb.com/a.jpg"] == 2
        else { throw ClientError("转发正文、作者会员、顶部相册或文中图片有误") }
        detail.initialID = "13"
        await detail.load(mid: nil, reset: true)
        guard detail.fullBody?.dynamic == "13", case .paragraph("专栏全文")? = detail.fullBody?.body.first else {
            throw ClientError("转为专栏的动态未显示正文")
        }
        print("PASS repost author VIP, complete Opus, album, inline images and article fallback")
    }

    @MainActor static func readFollowing(_ library: Library) async throws {
        library.select(.subscriptions)
        try await wait(library)
        guard let posts = library.following, posts.tab == "all" else { throw ClientError("未启用混合分类") }
        if posts.more {
            let previous = posts.cursor
            await posts.load(mid: nil, reset: false)
            try ContractCheck.check(posts.pageError == nil && posts.cursor != previous, "关注动态续页失败")
            print("PASS signed-in following pagination")
        }
        try ContractCheck.check(Set(posts.items.map(\.id)).count == posts.items.count, "出现重复动态")
        if posts.items.contains(where: { $0.video != nil }) { print("PASS signed-in video") }
        if posts.items.contains(where: { !$0.pictures.isEmpty }) { print("PASS signed-in illustrated post") }
        if posts.items.contains(where: { !$0.originalID.isEmpty }) { print("PASS signed-in repost") }
        print("PASS signed-in mixed feed, read only")
    }

    @MainActor static func run() async throws {
        let old = SocialNoticeBaseline(saved: ["0": 4, "1": 2, "6": 27], mask: 1 | 64)
        var restored = SocialNoticeBaseline(saved: old.saved, mask: 1 | 2 | 64)
        let increases = restored.changes([.following: 5, .others: 4, .fans: 27])
        try ContractCheck.check(increases == [.following] && old.saved["1"] == nil, "后台通知重复或泄露未选类别")
        print("PASS account notification baseline, masked counts and restart")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PageFixture.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let service = BiliService(session: session)
        let a = Task { try await service.request("/shared") }
        let b = Task { try await service.request("/shared") }
        try await Task.sleep(for: .milliseconds(20))
        a.cancel()
        _ = try await b.value
        do {
            _ = try await a.value
            throw ClientError("取消订阅的读取仍然返回结果")
        } catch is CancellationError {}
        try ContractCheck.check(PageFixture.count("/shared") == 1, "相同读取未合并")
        _ = try await service.request("/shared")
        try ContractCheck.check(PageFixture.count("/shared") == 2, "完成后的请求不应返回旧值")
        async let left = service.request("/context", referer: "https://fixture.invalid/a")
        async let right = service.request("/context", referer: "https://fixture.invalid/b")
        _ = try await (left, right)
        try ContractCheck.check(PageFixture.count("/context") == 2, "不同来源的读取不应合并")
        async let ackA = service.request("/update_ack")
        async let ackB = service.request("/update_ack")
        _ = try await (ackA, ackB)
        try ContractCheck.check(PageFixture.count("/update_ack") == 2, "带副作用的 GET 不能合并")
        let url = URL(string: "https://fixture.invalid/landing")!
        try await service.loadPage(url)
        try await service.loadPage(url)
        try ContractCheck.check(PageFixture.count("/landing") == 1, "重复预热")
        let lib = Library(api: service)
        func finish() async throws {
            let end = Date().addingTimeInterval(3)
            while lib.loading && Date() < end { try await Task.sleep(for: .milliseconds(10)) }
            try ContractCheck.check(lib.items.count == 1 && !lib.loading && lib.error == nil, "页面未完成读取")
        }
        let home = "/x/web-interface/wbi/index/top/feed/rcmd"
        lib.select(.home)
        try await finish()
        let first = lib.items
        lib.scrollTarget = first[0].id
        lib.scrollOffset = 21
        lib.select(.saved)
        lib.select(.home)
        lib.select(.home)
        lib.reloadAfterChange()
        try await wait(lib)
        try ContractCheck.check(lib.items == first && lib.scrollOffset == 21 && PageFixture.count(home) == 1,
            "返回、重选或子窗口操作意外更换推荐")
        lib.search = "搜索"
        lib.submit()
        try await wait(lib)
        lib.select(.home)
        try await wait(lib)
        try ContractCheck.check(lib.items == first && PageFixture.count(home) == 1, "搜索返回刷新推荐")
        lib.loadMore()
        try await wait(lib)
        try ContractCheck.check(lib.items.count == 2 && lib.items.first == first.first && PageFixture.count(home) == 2,
            "正常翻页失效")
        lib.refreshHead()
        try await wait(lib)
        try ContractCheck.check(lib.items.first?.title == "批次3" && PageFixture.count(home) == 3, "下拉未更新推荐")
        lib.reload()
        try await wait(lib)
        try ContractCheck.check(lib.items.first?.title == "批次4" && PageFixture.count(home) == 4, "手动刷新失效")
        print("PASS home restored without requests, pagination, pull and explicit refresh")
        let path = "/x/web-interface/popular"
        lib.select(.hot)
        try await finish()
        lib.scrollTarget = lib.items.first?.id
        lib.select(.precious)
        try await finish()
        lib.select(.hot)
        try ContractCheck.check(
            !lib.loading && lib.scrollTarget == "BV1YRxn6jE6e" && PageFixture.count(path) == 1, "返回未命中页面缓存")
        try await wait(lib)
        try ContractCheck.check(PageFixture.count(path) == 2, "返回未检查首页增量")
        lib.reload()
        try await finish()
        try ContractCheck.check(PageFixture.count(path) == 3, "手动刷新未重新请求")
        lib.select(.precious)
        lib.account = Profile(name: "Fixture", avatar: "", mid: 42)
        lib.select(.hot)
        try await finish()
        try ContractCheck.check(PageFixture.count(path) == 4, "不同账号复用页面")
        lib.cloudHistory = true
        lib.select(.history)
        try await wait(lib)
        lib.loadMore()
        try await wait(lib)
        lib.scrollTarget = lib.items.last?.id
        lib.scrollOffset = 72
        let tail = lib.scrollTarget
        lib.select(.saved)
        lib.select(.history)
        try ContractCheck.check(lib.items.count == 3 && !lib.loading && lib.refreshing, "未先展示历史缓存")
        try await wait(lib)
        try ContractCheck.check(lib.items.map(\.title) == ["new","changed","old","tail"] &&
            lib.scrollTarget == tail && lib.scrollOffset == 72 && PageFixture.count("/x/web-interface/history/cursor") == 3,
            "首批差量更新替换了历史尾部或位置")
        lib.loadMore()
        try await wait(lib)
        try ContractCheck.check(lib.items.last?.title == "last" && lib.next == nil, "恢复时未沿用末页游标")
        lib.refreshHead()
        try await wait(lib)
        try ContractCheck.check(lib.items.map(\.title) == ["rewatched","new","changed","old","tail"],
            "较早视频移回首位时误删后续页")
        print("PASS sidebar restore, one head read, merged metadata, preserved row offset and tail cursor")
        print(
            "PASS in-flight read sharing, cancellation isolation, warm-up, navigation cache, refresh, account switch")
        try await following()
    }
}
