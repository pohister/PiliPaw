import AppKit

@main struct CatalogCheck {
    static func check(_ ok: Bool, _ msg: String) throws { if !ok { throw ClientError(msg) } }
    static func spaceVideos() throws {
        let raw: Object = ["bvid": "BV17x411w7KC", "title": "投稿", "author": "作者", "mid": 42,
                           "created": 1_710_000_000, "length": "1:02:03", "play": 0, "video_review": 11,
                           "comment": 0, "is_charging_arc": true, "pic": "//i0.hdslb.com/example.jpg"]
        guard let post = Video.space(raw) else { throw ClientError("空间投稿丢失") }
        try check(post.duration == 3723 && post.mid == 42 && post.author == "作者"
                  && post.spaceInfo == SpaceVideoInfo(published: 1_710_000_000, danmaku: 11, comments: 0,
                                                      views: 0, badge: "充电专属"), "空间时长和投稿数据")
        let old = Video(id: "BV17x411w7KC", title: "旧记录", duration: 42)
        let data = try JSONEncoder().encode([old, post])
        let decoded = try JSONDecoder().decode([Video].self, from: data)
        try check(decoded == [old, post], "新旧记录兼容")
        let short = Video.space(["title": "频道", "param": "170001", "first_cid": 33, "length": "09:03",
                                 "publish_time_text": "上周", "play": 24, "danmaku": 0])
        try check(short?.id == post.id && short?.aid == 170001 && short?.cid == 33 && short?.duration == 543
                  && short?.spaceInfo?.publishedText == "上周" && short?.spaceInfo?.danmaku == 0,
                  "点赞投币频道 AV 与分 P")
        let part = Video.space(["bvid": post.id, "title": "合集", "pubdate": 1_720_000_000, "duration": 81,
                                "stat": ["view": 123, "danmaku": 12]])
        try check(part?.duration == 81 && part?.views == 123 && part?.spaceInfo?.published == 1_720_000_000
                  && part?.spaceInfo?.danmaku == 12 && part?.spaceInfo?.comments == nil, "合集数据")
        let hidden = Video.space(["bvid": post.id, "title": "无展示", "stat_hidden": true, "play": 55,
                                  "length": "01:xx", "comment": 1, "video_review": 0])
        try check(hidden?.duration == 0 && hidden?.views == 0 && hidden?.spaceInfo == SpaceVideoInfo(), "隐藏统计")
        let privateViews = Video.space(["bvid": post.id, "title": "隐藏播放量", "hide_click": true, "play": 88,
                                        "video_review": -1, "comment": 3])
        try check(privateViews?.spaceInfo == SpaceVideoInfo(comments: 3), "播放量隐私或未知统计")
        let lesson = Video.space(["bvid": post.id, "title": "课堂", "length": "00:00", "is_lesson_video": 1])
        try check(lesson?.duration == 0 && lesson?.spaceInfo?.badge == "课堂", "课堂未提供时长")
        try check(Video.space(["bvid": post.id, "title": "长视频", "length": "101：03"])?.duration == 6063
                  && Video(raw)?.spaceInfo == nil, "普通视频解析")
        print("PASS space archive times, publication, badges, counts, hidden and missing values, playlists, AV targets and records")
    }

    static func main() async {
        do {
            if CommandLine.arguments.contains("--space") {
                try spaceVideos()
                return
            }
            guard case .article(let n)? = CatalogKind.route("https://www.bilibili.com/read/cv73?x=1"), n == 73,
                case .catalogLink(.music, "au789")? = CatalogKind.route("https://www.bilibili.com/audio/au789"),
                case .catalogLink(.bubble, "123")? = CatalogKind.route("https://www.bilibili.com/tribee/home/123"),
                case .catalogLink(.matches, "321")? = CatalogKind.route(
                    "https://www.bilibili.com/match/data/detail/321"),
                case .catalogLink(.comics, "mc72")? = CatalogKind.route("https://manga.bilibili.com/detail/mc72"),
                case .catalogLink(.articles, "opus12")? = CatalogKind.route("https://www.bilibili.com/opus/12"),
                CatalogKind.route("MATRIX") == nil,
                CatalogKind.route("https://other.invalid/read/cv73") == nil
            else { throw ClientError("链接解析") }
            let article = try CatalogArticle([
                "content": "<p>一 &amp; 二</p><img data-src=\"//i0.hdslb.com/one.png\"><p>下一段</p>"
            ])
            guard article.body.count == 3, case .paragraph("一 & 二") = article.body[0],
                case .image("https://i0.hdslb.com/one.png") = article.body[1]
            else { throw ClientError("旧专栏解析") }
            let blocks: [Object] = [
                ["text": ["nodes": [["word": ["words": "正文"]]]]],
                ["pic": ["pics": [["url": "https://i0.hdslb.com/test.jpg"]]]], ["code": ["content": "print(42)"]],
            ]
            let modern = try CatalogArticle(["opus": ["content": ["paragraphs": blocks]]])
            try check(modern.body.count == 3, "图文解析")
            let markup = try ArticleHTML(
                "<h2>标题</h2><blockquote><b>引用</b></blockquote><table><tr><td>甲</td><td>乙</td></tr></table><script>ignored</script>"
            )
            guard markup.body.count == 3, case .heading("标题") = markup.body[0],
                case .styled(let quote) = markup.body[1],
                quote.quote, quote.runs.contains(where: { $0.bold }), case .table(let rows) = markup.body[2],
                rows == [["甲", "乙"]]
            else { throw ClientError("旧专栏复杂排版") }
            let nodes: [Object] = [
                ["word": ["words": "重点", "style": ["bold": true]]],
                ["rich": ["text": "用户", "type": "RICH_TEXT_NODE_TYPE_AT", "rid": "27"]],
            ]
            let paragraph: Object = ["align": 1, "text": ["nodes": nodes]]
            let modules: [Object] = [
                ["module_type": "MODULE_TYPE_AUTHOR", "module_content": NSNull(), "module_title": NSNull()],
                ["module_content": ["paragraphs": [paragraph]]], ["module_title": ["text": "图文测试"]],
            ]
            let opus = try CatalogArticle.opus([
                "item": ["basic": ["comment_type": 17, "comment_id_str": "19"], "modules": modules]
            ])
            guard case .styled(let line)? = opus.body.first, line.alignment == 1, line.runs[0].bold,
                line.runs[1].link?.host == "space.bilibili.com", opus.replyID == 19
            else { throw ClientError("Opus 富文本") }
            try check(
                ArticleReaction(["status": 1, "disabled": true]) == nil
                    && ArticleReaction(["status": true])?.active == true, "图文交互权限")
            let body = try ArticleReaction.favoriteRequest("345", remove: false)
            let request = try JSONSerialization.jsonObject(with: body) as? Object
            try check(
                request?.object("entity").text("object_id_str") == "345" && request?.int("action") == 3, "图文收藏请求")
            let page = CatalogPage.shop(
                [
                    "data": [
                        [
                            "title": "测试", "netPrice": ["priceSymbol": "¥", "netPrice": "10"],
                            "benefitInfos": [["prefix": "减", "amount": "1"]],
                        ]
                    ], "haveNextPage": true, "nextSearchAfter": 19,
                ], after: 0)
            try check(page.cursor == 19 && page.more && page.items.first?.summary == "¥10 · 减1", "小店分页")
            try check(
                CatalogProduct.url("javascript:alert(1)") == nil
                    && BiliService.catalogImageURL("https://other.invalid/a.jpg") == nil, "外链校验")
            try check(
                ComicEpisode(["id": 1])?.available == false
                    && ComicEpisode(["id": 1, "is_locked": true])?.available == false
                    && ComicEpisode(["id": 2, "is_locked": false, "is_drm": 1])?.available == false, "未授权或加密漫画")
            let release: Object = ["season_id": 66, "episode_id": 9, "published": 1, "pub_time": "12:00"]
            let ahead: Object = ["season_id": 88, "episode_id": 12, "published": 0, "pub_time": "10:00"]
            let days = ScheduleDay.merged([
                (1, [["date_ts": 1, "episodes": [release]]]), (4, [["date_ts": 1, "episodes": [ahead]]]),
            ])
            try check(
                days.count == 1 && days[0].programs.count == 2
                    && days[0].programs.first?.video.requestedEpisode == nil
                    && days[0].programs.last?.video.requestedEpisode == 9, "番剧与国创日程")
            try check(CatalogMatch(["contest_status": 1]).score == "VS", "比赛未开赛")
            guard let au = CatalogAudio(Video(id: "au:888", title: "音频")),
                CatalogAudio(Video(id: "BV1aa411p7b4", title: "视频")) == nil
            else { throw ClientError("AU 标识") }
            let audioCard: Object = ["id": "516", "title": "单曲", "cover": "//i0.hdslb.com/test.png", "label": "原创歌曲"]
            let metadata: Object = [
                "module_dynamic": ["major": ["music": audioCard]], "module_author": ["mid": 68, "name": "音乐人"],
            ]
            let original: Object = ["id_str": "12", "modules": metadata]
            let forwarded: Object = ["id_str": "77", "modules": ["module_author": ["mid": 888]], "orig": original]
            guard let direct = Post(original)?.audio, let converted = Post(forwarded)?.audio,
                direct.id == 516, converted.song.id == "au:516", converted.song.mid == 68, converted.label == "原创歌曲",
                converted.song.aid == nil
            else { throw ClientError("音频动态转发不能使用转发者或关联视频编号") }
            let favorite = Video(["type": 12, "upper": ["mid": 68], "id": 516, "title": "单曲", "bvid": "BV1aa411p7b4"])
            try check(favorite?.id == "au:516" && favorite?.aid == nil, "音频收藏应优先使用 SID")
            let songs = [Video(id: "au:23", title: "前曲"), direct.song, Video(id: "au:88", title: "后曲")]
            let queue = CatalogPage(songs: songs)
            try check(
                queue.songs(startingAt: direct.song).map(\.id) == ["au:516", "au:88"]
                    && queue.songs(startingAt: au.song).isEmpty, "从选中曲目开始连播")
            try check(
                SocialLink("https://www.bilibili.com/audio/au516?from=test") == .audio(516)
                    && SocialLink("AU516") == .audio(516)
                    && SocialLink("https://untrusted.invalid/audio/au516") == nil, "音频链接跳转")
            print("PASS original and forwarded AU posts, favorite type 12, audio links and start position")
            let delta = try au.favorite(from: [20, 15], to: [15, 19, 5])
            try check(
                au.query(91) == ["type": "12", "rid": "888", "up_mid": "91"]
                    && delta == ["resources": "888:12", "add_media_ids": "5,19", "del_media_ids": "20"], "音频收藏")
            let sharing = try JSONSerialization.jsonObject(with: au.share("音乐", privateOnly: true)) as? Object
            let src = sharing?.object("web_repost_src").object("revs_id")
            try check(
                src?.int("rid") == 888 && src?.int("dyn_type") == 256 && sharing?.object("dyn_req").int("scene") == 5
                    && sharing?.object("dyn_req").object("option").int("private_pub") == 1, "分享音频动态")
            guard case .aid(222)? = CatalogMatch.replay(["playback": "bilibili://video/222"], title: ""),
                case .aid(555)? = CatalogMatch.replay(["playback": "https://www.bilibili.com/video/av555"], title: ""),
                case .video(let part)? = CatalogMatch.replay(
                    ["playback": "https://www.bilibili.com/video/BV1aa411p7b4?p=3"], title: ""), part.partIndex == 3,
                case .video(let season)? = CatalogMatch.replay(
                    ["playback": "https://www.bilibili.com/bangumi/play/ep111"], title: ""),
                season.requestedEpisode == 111,
                CatalogMatch.replay(["playback": "https://unknown.invalid/video/av32"], title: "") == nil,
                CatalogMatch.Team(["logo": "/a.png"]).icon == "https://i1.hdslb.com/a.png",
                CatalogMatch.Team(["logoFull": "//i0.hdslb.com/b.png", "logo": "/a.png"]).icon
                    == "https://i0.hdslb.com/b.png"
            else { throw ClientError("比赛队徽与多类型回放") }
            print("PASS AU favorite changes, share payload, match replay routes and logos")
            print("PASS article structure and Opus, shop, comic permissions, calendar, match status")
            let filter = IndexFilters([
                "order": [["field": "4", "sort": "0"]],
                "filter": [["field": "area", "name": "地区", "values": [["name": "全部", "keyword": "-1"]]]],
            ])
            try check(
                filter.defaults()["area"] == "-1" && filter.defaults()["order"] == "4" && filter.ascending.isEmpty,
                "影视筛选")
            let (action, payload) = try CatalogReviewAction.write(nil, 4, "  一篇测试短评 ", true).payload(66)
            try check(
                action == "short/post" && payload["score"] == "8" && payload["share_feed"] == "1"
                    && payload["content"] == "一篇测试短评", "短评请求")
            print("PASS catalog routes, HTML and rich text, filters, review request")
            try await nativeMedia()
            if CommandLine.arguments.contains("--extra") {
                let client = BiliService()
                guard try await client.account() == nil else { throw ClientError("需要独立访客环境") }
                let sample = try await client.catalogPage(.browse(.bubble, "1"), page: 1, filters: [:])
                guard let id = sample.items.first(where: { $0.id != "0" })?.id else { throw ClientError("没有公开小站样本") }
                let result = try await client.catalogOpus(id)
                let article = try CatalogArticle.opus(result)
                try check(!article.body.isEmpty, "小站图文缺少正文")
                print("PASS guest Opus with null fields")
                _ = try await client.catalogPage(.channel(2, .comics), page: 1, filters: [:])
                _ = try await client.catalogPage(.channel(2, .shop), page: 1, filters: [:])
                print("PASS guest comic and shop channels")
            }
            if CommandLine.arguments.contains("--pgc") {
                let client = BiliService()
                guard try await client.account() == nil else { throw ClientError("需要独立访客环境") }
                let china = try await client.catalogCalendar(4)
                let anime = try await client.catalogCalendar(1)
                let calendar = ScheduleDay.merged([(1, anime), (4, china)])
                try check(!calendar.isEmpty && calendar.contains(where: { $0.today }), "未返回更新日程")
                print("PASS timeline", calendar.count)
                let cinema = ["index_type": "102", "type": "0"]
                let parameters = IndexFilters(
                    try await client.request("/pgc/season/index/condition", cinema).object("data"))
                var fields = parameters.defaults().merging(cinema) { _, new in new }
                fields["page"] = "1"
                fields["pagesize"] = "21"
                let results = try await client.request("/pgc/season/index/result", fields).object("data").items(
                    "list")
                try check(!results.isEmpty, "影视综合索引")
                print("PASS cinema", results.count)
                let type = ["season_type": "1", "type": "0"]
                let config = try await client.request("/pgc/season/index/condition", type).object("data")
                let schema = IndexFilters(config)
                try check(!schema.fields.isEmpty && !schema.orders.isEmpty, "筛选项缺失")
                var params = schema.defaults().merging(type) { _, new in new }
                params["page"] = "1"
                params["pagesize"] = "21"
                let page = try await client.request("/pgc/season/index/result", params).object("data")
                try check(!page.items("list").isEmpty, "影视列表为空")
                print("PASS PGC facets", schema.fields.count, "series", page.items("list").count)
                let metadata = try await client.request(
                    "/pgc/view/web/season", ["season_id": page.items("list")[0].text("season_id")])
                let mid = metadata.object("result").text("media_id")
                try check(!mid.isEmpty, "缺少 media_id")
                for name in ["long", "short"] {
                    let data = try await client.request(
                        "/pgc/review/" + name + "/list",
                        ["media_id": mid, "ps": "20", "sort": "0", "web_location": "666.19"]
                    ).object("data")
                    let rows = data.items("list").compactMap(CatalogReview.init)
                    try check(!rows.isEmpty, "点评列表为空")
                    print("PASS review", name, rows.count)
                }
            }
            guard CommandLine.arguments.contains("--guest") else { return }
            let api = BiliService()
            guard try await api.account() == nil else { throw ClientError("需要独立访客环境") }
            var errors = 0
            for (name, source) in [
                ("article", CatalogSource.browse(.articles, "")), ("AU", .browse(.music, "au1000000")),
                ("match", .browse(.matches, "100")), ("course", .browse(.courses, "ss1")),
                ("bubble", .browse(.bubble, "1")), ("articles of creator", .channel(2, .article)),
                ("audio of creator", .channel(2_026_918, .audio)), ("matches search", .browse(.matches, "")),
            ] {
                do {
                    let result = try await api.catalogPage(source, page: 1, filters: [:])
                    try check(!result.items.isEmpty, "空列表")
                    print(name, result.items.count)
                    if name == "AU", case .video(let song) = result.items[0].target {
                        let sources = try await api.catalogSources(song, preferHEVC: false)
                        try check(!sources.isEmpty, "无音频流")
                        print("audio source available")
                    }
                    if name == "article", case .route(.article(let id)) = result.items[0].target {
                        let value = try await api.catalogArticle(id)
                        print("article blocks", value.body.count)
                    }
                } catch {
                    errors += 1
                    print(name, error.localizedDescription)
                }
            }
            if errors > 0 { throw ClientError("\(errors) 个访客接口检查未通过") }
        } catch {
            print(error.localizedDescription)
            exit(1)
        }
    }
}

extension CatalogCheck {
    @MainActor static func nativeMedia() async throws {
        let products: [Object] = [
            ["title": "普通款", "netPrice": ["netPrice": "1,299.9"]],
            ["title": "优惠款", "netPrice": ["netPrice": "99.9"], "benefitInfos": [["prefix": "减", "amount": "3"]]],
            ["title": "无标价"],
        ]
        let shop = CatalogPage.shop(
            [
                "data": products, "showMoreTab": true, "showMoreDesc": "完整店铺",
                "clickUrl": "https://mall.bilibili.com/",
            ], after: 0)
        let filter = ShowcaseBrowser()
        filter.order = .ascending
        filter.update(shop.items)
        try check(filter.filtered.map(\.title) == ["优惠款", "普通款", "无标价"], "小店价格排序")
        filter.promotions = true
        filter.update(shop.items)
        try check(
            filter.filtered.map(\.title) == ["优惠款"] && shop.storeTitle == "完整店铺"
                && shop.store.map(CatalogProduct.isBiliSite) == true, "小店优惠筛选和站内商家")
        let external = CatalogProduct.url("https://mall.bilibili.com.other.invalid/")
        try check(external.map(CatalogProduct.isBiliSite) == false, "第三方商家仅交给外部浏览器")
        let pictures: [Object] = [["pic": ["pics": [["url": "//i0.hdslb.com/1.jpg", "width": 512, "height": 256]]]]]
        let rendered = try CatalogArticle(["opus": ["content": ["paragraphs": pictures]]])
        try check(rendered.aspectRatios["https://i0.hdslb.com/1.jpg"] == 2, "预留图像尺寸")
        print("PASS loaded product ordering, promotions, vendor origin, picture dimensions")

        guard let au = CatalogAudio(Video(id: "au:234", title: "音频")) else { throw ClientError("缺少 AU") }
        let normal = try CatalogCoin(au, info: ["id": 234, "limit": 0, "crtype": 1], state: ["data": 0])
        let linked = try CatalogCoin(au, info: ["id": 234, "limit": 0, "crtype": 3], state: ["data": 1])
        try check(try normal.fields(2) == ["sid": "234", "multiply": "2"] && linked.remaining == 0, "音频投币参数")
        try check((try? linked.fields(1)) == nil && (try? normal.fields(0)) == nil, "禁止重复或非法投币")
        try check(
            (try? CatalogCoin(au, info: ["id": 234, "limit": 1, "crtype": 1], state: ["data": 0])) == nil, "受限音频")
        try check((try? CatalogCoin(au, info: ["id": 234, "limit": 0, "crtype": 1], state: [:])) == nil, "未知已投币状态")
        print("PASS AU website coin payload, status and spending limits (offline)")
        let content: Object = [
            "title": "书名", "id": 34, "ep_list": [["id": 99, "is_locked": true], ["id": 7, "is_locked": false]],
        ]
        let embedded = try JSONSerialization.data(withJSONObject: ["data": ["seasonData": content]])
        let html =
            Data(#"<script id="vike_pageContext" type="application/json">"#.utf8) + embedded + Data("</script>".utf8)
        let book = try ComicCatalog.parse(html, expected: 34)
        try check(
            book.chapters.count == 2 && book.chapters.last?.available == true && !book.chapters[0].available
                && (try? ComicCatalog.parse(html, expected: 1)) == nil, "漫画目录及匹配")
        let cards: [Object] = [
            ["ugc": ["title": "视频", "id_str": "73"]],
            ["common": ["title": "活动", "desc1": "第一行", "desc2": "第二行"]],
            ["item_null": ["text": "内容已删除"]],
            ["vote": ["desc": "正片", "vote_id": "98", "join_num": 45]],
            ["live": ["title": "直播", "id_str": "7"]],
            ["opus": ["title": "图文", "jump_url": "https://www.bilibili.com/opus/121"]],
            ["music": ["id_str": "72", "title": "歌曲"]],
            ["goods": ["items": [["name": "商品", "price": "¥13"], ["name": "另一件商品"]]]],
            ["eva3_user": ["info": ["user": ["name": "用户名", "mid": "18"]]]],
            ["eva3_video": ["info": ["bvid": "BV1aa411p7b4", "stat_infos": [["text": "播放 1"]]]]],
            ["eva3_opus": ["info": ["opus_id": "71", "content": "内容"]]],
            ["eva3_toy": ["info": ["title": "玩具", "jump_uri": "https://mall.bilibili.com/"]]],
            ["eva3_vote": ["info": ["title": "问题", "vote_id": 93]]],
            [
                "eva3_comment": [
                    "info": ["link_show_text": "回复", "source": ["desc": "测试评论"]],
                    "resource_url": "https://t.bilibili.com/14",
                ]
            ],
        ]
        let blocks = cards.map { ["link_card": ["card": $0]] }
        let references = try CatalogArticle(["opus": ["content": ["paragraphs": blocks]]]).body.compactMap {
            entry -> ArticleReference? in
            if case .reference(let value) = entry { return value }
            return nil
        }
        try check(references.count == 15, "专用卡片数量")
        try check(
            references[3].destination?.absoluteString == "piliplus-vote://show/98"
                && references[9].destination?.host == "space.bilibili.com" && references[10].caption == "播放 1"
                && references[14].caption == "测试评论", "卡片字段")
        let old = try CatalogArticle(["ops": [["insert": ["article-card": ["id": "cv854", "alt": "专栏"]]]]])
        guard case .reference(let card)? = old.body.first, card.destination?.lastPathComponent == "cv854" else {
            throw ClientError("旧卡片")
        }
        let formula = "x+y & z"
        let request = try CatalogEquations.endpoint(formula)
        let node = ArticleRun.node(["formula": ["latex_content": formula]])
        try check(node?.media == .formula(formula) && request.absoluteString.contains("x%2By%20%26%20z"), "公式编码")
        let malicious = Data(#"<svg width="2ex" height="3ex"><use href="https://external.invalid/"/></svg>"#.utf8)
        try check((try? CatalogEquations.image(malicious)) == nil, "禁止外部引用")
        print(
            "PASS official chapter metadata, 14 card types, legacy cards, formula parsing and external SVG rejection")
        if CommandLine.arguments.contains("--public") {
            let service = BiliService()
            let directory = try await service.catalogComic(26009)
            let available = directory.chapters.filter(\.available)
            try check(!available.isEmpty && directory.chapters.count > available.count, "公开漫画目录")
            print("PASS guest comic directory", directory.chapters.count, "entries", available.count, "unlocked")
            let image = try await CatalogEquations.shared.load(#"\frac{1}{2}x^2"#)
            guard image.size.width > 40, image.size.height > 40, let bytes = image.tiffRepresentation,
                let bitmap = NSBitmapImageRep(data: bytes)
            else { throw ClientError("公式尺寸") }
            let hasInk = (0..<bitmap.pixelsWide).contains { x in
                (0..<bitmap.pixelsHigh).contains { y in (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.35 }
            }
            try check(hasInk, "公式图像为空")
            print("PASS MathJax native SVG", bitmap.pixelsWide, "x", bitmap.pixelsHigh, "visible pixels")
        }
    }
}
