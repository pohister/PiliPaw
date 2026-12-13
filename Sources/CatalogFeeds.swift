import Foundation

extension Video {
    var catalogStream: Bool { id.hasPrefix("au:") || id.hasPrefix("course:") }
}

private func joined(_ parts: String...) -> String { parts.filter { !$0.isEmpty }.joined(separator: " · ") }
private func validID(_ input: String) throws -> Int {
    guard let value = Int(input), value > 0 else { throw ClientError("请输入有效的编号或对应页面链接") }
    return value
}
private func articleRow(_ item: Object) -> CatalogRow? {
    let uri = item.text("uri")
    let legacy = uri.hasPrefix("bilibili://article/") ? Int(uri.dropFirst("bilibili://article/".count)) : nil
    let id = item.int("id") > 0 ? item.int("id") : legacy ?? 0
    guard id > 0 else { return nil }
    let pictures = (item["image_urls"] as? [String]) ?? (item["origin_image_urls"] as? [String]) ?? []
    let author = item.object("author").text("name")
    let stats = item.object("stats")
    let detail = joined(
        author.isEmpty ? item.text("author") : author, item.text("publish_time_text"),
        stats["view"] == nil ? "" : countText(stats.int("view")) + " 阅读",
        stats["reply"] == nil ? "" : countText(stats.int("reply")) + " 评论",
        item.text("summary"), item.text("desc"))
    return CatalogRow(
        "cv\(id)", CatalogArticle.plain(item.text("title")), CatalogArticle.plain(detail),
        pictures.first ?? item.text("banner_url"), .route(.article(id)))
}
private func clipRow(_ video: Video) -> CatalogRow {
    CatalogRow(
        video.id, video.title, joined(video.author, video.duration > 0 ? clockText(Double(video.duration)) : ""),
        video.cover, .video(video))
}

extension BiliService {
    func catalogSources(_ video: Video, preferHEVC: Bool) async throws -> [Source] {
        if video.id.hasPrefix("au:") {
            let sid = try validID(String(video.id.dropFirst(3)))
            let data = try await request(
                "/audio/music-service-c/web/url", ["sid": String(sid), "privilege": "2", "quality": "2"],
                referer: "https://www.bilibili.com/audio/au\(sid)"
            ).object("data")
            guard let link = (data["cdns"] as? [String])?.first, let url = URL(string: https(link)),
                url.scheme == "https", url.host != nil
            else { throw ClientError("当前音频暂无可用播放地址") }
            return [
                Source(
                    id: data.int("type"), label: "音频", video: url.absoluteString, audio: nil, codec: "", frameRate: ""
                )
            ]
        }
        let episode = try validID(String(video.id.dropFirst("course:".count)))
        guard let aid = video.aid, aid > 0, video.cid > 0 else { throw ClientError("课堂未提供当前课时的播放信息") }
        let root = try await request(
            "/pugv/player/web/playurl",
            [
                "ep_id": String(episode), "avid": String(aid), "cid": String(video.cid), "qn": "120", "fnval": "4048",
                "fnver": "0", "fourk": "1",
            ], referer: "https://www.bilibili.com/cheese/play/ep\(episode)")
        let data = root.object("data")
        guard data.int("is_drm") == 0 else { throw ClientError("该课时需要受保护的播放环境") }
        return try parseStreams(data, preferHEVC: preferHEVC)
    }
    func catalogPage(_ source: CatalogSource, page: Int, filters: [String: String]) async throws -> CatalogPage {
        let pn = String(page)
        switch source {
        case .browse(let kind, let input):
            switch kind {
            case .articles:
                if input.hasPrefix("rl") {
                    let id = try validID(String(input.dropFirst(2)))
                    let data = try await request(
                        "/x/article/list/web/articles", ["id": String(id), "web_location": "333.1400"]
                    ).object("data")
                    let collection = data.object("list")
                    let owner = data.object("author")
                    let details = joined(
                        owner.text("name"), collection.text("summary"),
                        collection.text("articles_count") + " 篇", countText(collection.int("words")) + " 字",
                        countText(collection.int("read")) + " 阅读")
                    var page = CatalogPage(
                        title: collection.text("name"), summary: details,
                        items: data.items("articles").compactMap(articleRow))
                    if owner.int("mid") > 0 {
                        page.items.insert(
                            CatalogRow(
                                "author", owner.text("name"), "文集作者", owner.text("face"),
                                .route(.author(owner.int("mid")))), at: 0)
                    }
                    page.link = URL(string: "https://www.bilibili.com/read/readlist/rl" + String(id))
                    return page
                }
                if input.isEmpty {
                    let rows = try await request("/x/article/recommends", ["cid": "0", "pn": pn, "ps": "20"]).items(
                        "data")
                    return CatalogPage(title: "推荐专栏", items: rows.compactMap(articleRow), more: !rows.isEmpty)
                }
                let data = try await request(
                    "/x/web-interface/wbi/search/type",
                    ["keyword": input, "search_type": "article", "page": pn, "page_size": "20"], signed: true
                ).object("data")
                guard data.text("v_voucher").isEmpty else { throw ClientError("站点需要验证，请在账号入口完成登录后重试") }
                return CatalogPage(
                    title: input, items: data.items("result").compactMap(articleRow),
                    more: page < data.int("numPages"))
            case .comics:
                if input.isEmpty { return CatalogPage(title: "漫画", summary: "输入作品编号 mc、单话链接或作者 UID，可查看作品与授权章节。") }
                if let comic = ComicAddress(input) {
                    let id = comic.book
                    return CatalogPage(
                        title: "作品",
                        items: [CatalogRow(input, "漫画 " + input, "目录与阅读", "", .present(.comic(id, input, "", "")))])
                }
                return try await channelPage(try validID(input), tab: .comics, page: page, filters: [:])
            case .music: return try await catalogMusic(input, page: page)
            case .matches: return try await catalogMatches(input, page: page)
            case .courses: return try await catalogCourses(input, page: page)
            case .bubble: return try await catalogBubble(input, page: page, filters: filters)
            case .index: throw ClientError("请在影视筛选中选择分区")
            }
        case .channel(let uid, let tab): return try await channelPage(uid, tab: tab, page: page, filters: filters)
        case .playlist(let uid, let id, let season):
            let params =
                season
                ? ["mid": String(uid), "season_id": String(id), "page_num": pn, "page_size": "30"]
                : [
                    "mid": String(uid), "series_id": String(id), "only_normal": "true", "sort": "asc", "pn": pn,
                    "ps": "30",
                ]
            let root = try await request(
                season ? "/x/polymer/web-space/seasons_archives_list" : "/x/series/archives", params)
            let data = root.object("data")
            let rows = data.items("archives").compactMap(Video.space)
            return CatalogPage(
                title: season ? "合集视频" : "系列视频", items: rows.map(clipRow),
                more: page * 30 < data.object("page").int("total"))
        }
    }

    private func catalogMusic(_ input: String, page: Int) async throws -> CatalogPage {
        if input.isEmpty {
            let music = try await feed(
                .ranking, query: "", page: 1, cursor: nil, folder: nil, order: "totalrank", category: "3")
            return CatalogPage(
                title: "音乐区排行榜", summary: "可直接输入音频 au 号、MA 编号或音乐人 UID 浏览独立音频。", items: music.videos.map(clipRow))
        }
        if input.hasPrefix("MA") {
            let song = try await request(
                "/x/copyright-music-publicity/bgm/detail", ["music_id": input, "relation_from": "bgm_page"],
                signed: true
            ).object("data")
            var result = CatalogPage(
                title: song.text("music_title"),
                summary: joined(song.text("origin_artist"), song.text("album"), song.text("music_publish")),
                musicID: input, wished: song["wish_listen"] as? Bool == true)
            result.feature = .music(CatalogMusic(song))
            result.link = URL(string: "https://music.bilibili.com/h5/music-detail?music_id=" + input)
            if song.text("mv_bvid").hasPrefix("BV") {
                var film = Video(id: song.text("mv_bvid"), title: "播放 MV", cover: https(song.text("mv_cover")))
                film.cid = song.int("mv_cid")
                result.items.append(clipRow(film))
            }
            let comments = song.object("music_comment")
            if comments.int("oid") > 0 {
                result.items.append(
                    CatalogRow(
                        "comments", "歌曲评论 · " + comments.text("nums"), "", "",
                        .route(
                            .repliesFor(
                                comments.int("page_type") > 0 ? comments.int("page_type") : 47, comments.int("oid"),
                                song.text("music_title")))))
            }
            for author in song.items("artists_list") {
                if author.int("mid") <= 0 {
                    result.items.append(
                        CatalogRow(
                            "artist" + author.text("name"), author.text("name"), author.text("identity"),
                            author.text("face"), .present(.text("音乐人", author.text("name")))))
                    continue
                }
                result.items.append(
                    CatalogRow(
                        "artist" + author.text("mid"), author.text("name"), author.text("identity"),
                        author.text("face"), .route(.author(author.int("mid")))))
            }
            do {
                let list = try await request("/x/copyright-music-publicity/bgm/recommend_list", ["music_id": input])
                    .object("data").items("list")
                result.items += list.compactMap { row -> CatalogRow? in
                    guard var video = Video(row) else { return nil }
                    video.author = row.text("up_nick_name")
                    let labels = row.items("label_list").map { $0.text("name") }.joined(separator: " ")
                    return CatalogRow(
                        video.id, video.title,
                        joined(
                            video.author, labels, countText(video.views) + " 播放",
                            clockText(Double(video.duration))), video.cover, .video(video))
                }
            } catch { result.summary += "\n关联视频加载失败 · " + error.localizedDescription }
            return result
        }
        guard input.lowercased().hasPrefix("au") else {
            return try await channelPage(try validID(input), tab: .audio, page: page, filters: [:])
        }
        let sid = try validID(String(input.dropFirst(2)))
        let row = try await request("/audio/music-service-c/web/song/info", ["sid": String(sid)]).object("data")
        var song = Video(
            id: "au:\(sid)", title: row.text("title"), cover: https(row.text("cover")), author: row.text("uname"),
            duration: row.int("duration"))
        song.mid = row.int("uid")
        var entries = [
            CatalogRow(
                "song", "播放音频", joined(song.author, clockText(Double(song.duration))), song.cover, .video(song))
        ]
        if let linked = Video(row) {
            entries.append(CatalogRow("mv", "关联视频", song.title, song.cover, .video(linked)))
        }
        if row.int("uid") > 0 {
            entries.append(CatalogRow("artist", song.author, "查看全部音频", "", .child(.channel(row.int("uid"), .audio))))
        }
        entries.append(
            CatalogRow(
                "comments", "音频评论 · " + row.object("statistic").text("comment"), "", "",
                .route(.repliesFor(14, sid, song.title))))
        let stat = row.object("statistic")
        let facts = joined(
            row.text("author"), countText(stat.int("play")) + " 播放", countText(stat.int("collect")) + " 收藏",
            row.text("intro"))
        var info = CatalogPage(title: song.title, summary: facts, items: entries)
        info.track = song
        info.link = CatalogAudio(song)?.link
        if row.int("uid") > 0 {
            info.items.append(CatalogRow("space", song.author, "打开个人空间", "", .route(.author(row.int("uid")))))
        }
        if let link = info.link {
            info.items.append(CatalogRow("site", "站点音频页", "查看站点提供的音频互动", "", .route(.web(song.title, link))))
        }
        return info
    }

    private func catalogCourses(_ input: String, page: Int) async throws -> CatalogPage {
        if input.isEmpty {
            let profile = try await account()
            guard let profile else { return CatalogPage(title: "课堂", summary: "登录后查看收藏的课程，也可以输入课堂链接或 UP 主 UID。") }
            return try await courseListings(mid: profile.mid, page: page, favorites: true)
        }
        guard input.hasPrefix("ss") || input.hasPrefix("ep") else {
            return try await courseListings(mid: try validID(input), page: page, favorites: false)
        }
        let id = try validID(String(input.dropFirst(2)))
        let root = try await request(
            "/pugv/view/web/season",
            [input.hasPrefix("ep") ? "ep_id" : "season_id": String(id), "pn": String(page), "ps": "100"])
        let data = root.object("data")
        var episodes = data.items("episodes")
        if input.hasPrefix("ep"), let i = episodes.firstIndex(where: { $0.int("id") == id }) {
            let target = episodes.remove(at: i)
            episodes.insert(target, at: 0)
        }
        let rows = episodes.map { row -> CatalogRow in
            var video = Video(
                id: "course:" + row.text("id"), title: data.text("title") + " · " + row.text("title"),
                cover: https(row.text("cover")), duration: row.int("duration"))
            video.aid = row.int("aid")
            video.cid = row.int("cid")
            let allowed = row["episode_can_view"] as? Bool == true && row["playable"] as? Bool == true
            let note = allowed ? "" : "当前账号不可播放"
            return CatalogRow(
                video.id, row.text("title"), joined(note, row.text("subtitle"), clockText(Double(video.duration))),
                video.cover, allowed ? .video(video) : .present(.text(row.text("title"), note)))
        }
        var result = CatalogPage(
            title: data.text("title"), summary: data.object("brief").text("content"), items: rows,
            more: data.object("episode_page").int("next") == 1)
        if data.int("season_id") > 0 {
            result.courseID = data.int("season_id")
            result.courseSaved = data.object("user_status").int("favored") == 1
            result.link = URL(string: "https://www.bilibili.com/cheese/play/ss" + data.text("season_id"))
        }
        return result
    }
    private func courseListings(mid: Int, page: Int, favorites: Bool) async throws -> CatalogPage {
        let size = favorites ? 20 : 30
        let data = try await request(
            favorites ? "/pugv/app/web/favorite/page" : "/pugv/app/web/season/page",
            ["pn": String(page), "ps": String(size), "mid": String(mid), "web_location": "333.1387"]
        ).object("data")
        let courses = data.items("items").map { row in
            CatalogRow(
                row.text("season_id"), row.text("title"), joined(row.text("status"), row.text("ctime")),
                row.text("cover"), .child(.browse(.courses, "ss" + row.text("season_id"))))
        }
        return CatalogPage(
            title: favorites ? "我的收藏课程" : "TA 的课堂", items: courses, more: data.object("page").int("next") > page)
    }
    private func catalogMatches(_ input: String, page: Int) async throws -> CatalogPage {
        if Int(input) == nil {
            let query = input.isEmpty ? "赛事" : input
            let data = try await request(
                "/x/web-interface/wbi/search/all/v2", ["keyword": query, "page": String(page), "platform": "pc"],
                signed: true
            ).object("data")
            guard data.text("v_voucher").isEmpty else { throw ClientError("站点需要验证，请在账号入口完成登录后重试") }
            var entries = [CatalogRow]()
            for group in data.items("result") {
                if group.text("result_type") == "esports" {
                    for match in group.items("data").flatMap({ $0.items("contest") }) {
                        let name = joined(
                            match.object("homeTeam").text("title"), match.object("awayTeam").text("title"))
                        entries.append(
                            CatalogRow(
                                match.text("ID"), name, match.object("season").text("title"),
                                match.object("season").text("logo"), .child(.browse(.matches, match.text("ID")))))
                    }
                }
                if group.text("result_type") == "video" {
                    entries += group.items("data").compactMap(Video.init).map(clipRow)
                }
            }
            return CatalogPage(title: query + " · 赛程与视频", items: entries, more: page < data.int("numPages"))
        }
        let id = try validID(input)
        let match = try await request("/x/esports/match/info", ["cid": String(id), "platform": "2"]).object("data")
            .object("contest")
        guard !match.isEmpty else { throw ClientError("没有找到此比赛") }
        let kickoff =
            match.int("stime") > 0
            ? Date(timeIntervalSince1970: Double(match.int("stime"))).formatted(
                date: .abbreviated, time: .shortened) : ""
        var result = CatalogPage(
            title: match.object("season").text("title"), summary: joined(match.text("game_stage"), kickoff))
        result.feature = .match(CatalogMatch(match))
        result.link = URL(string: "https://www.bilibili.com/match/data/detail/" + String(id))
        if !match.text("watch_point").isEmpty { result.summary += " · " + match.text("watch_point") }
        if match.int("live_room") > 0 {
            result.items.append(
                CatalogRow(
                    "live", match.int("contest_status") == 2 ? "观看直播" : "打开赛事直播间", "", "",
                    .video(Video(id: "live:" + match.text("live_room"), title: result.title))))
        }
        if let target = CatalogMatch.replay(match, title: result.title) {
            result.items.append(CatalogRow("replay", "播放回放", "", "", target))
        }
        if let collection = Video.identifier(in: match.text("collection_bvid")), collection != match.text("bvid"),
            collection != Video.identifier(in: match.text("playback"))
        {
            result.items.append(
                CatalogRow("collection", "赛事集锦", "", "", .video(Video(id: collection, title: result.title))))
        }
        result.items.append(CatalogRow("reply", "赛事讨论", "", "", .route(.repliesFor(27, id, result.title))))
        return result
    }
    private func catalogBubble(_ input: String, page: Int, filters: [String: String]) async throws -> CatalogPage {
        guard !input.isEmpty else { return CatalogPage(title: "小站", summary: "粘贴小站链接或输入 tribee 编号，可以浏览站内分类与帖子。") }
        var params = [
            "tribee_id": String(try validID(input)), "page_size": "20", "page_num": String(page),
            "web_location": "333.40165",
        ]
        params["category_id"] = filters["category_id"]
        params["sort_type"] = filters["sort_type"]
        let data = try await request("/x/tribee/v1/dyn/all", params).object("data")
        let info = data.object("base_info").object("tribee_info")
        let content = data.object("content")
        let entries = content.items("dyn_list").map { row in
            let meta = row.object("meta")
            return CatalogRow(
                row.text("dyn_id"), row.text("title"),
                joined(meta.text("author"), meta.text("time_text"), meta.text("reply_count")), "",
                .route(.dynamicDetail(row.text("dyn_id"))))
        }
        var facets = [CatalogFacet]()
        let categories = data.object("category").items("category_list").map {
            FolderOption(id: $0.text("id"), label: $0.text("name"))
        }
        if !categories.isEmpty { facets.append(CatalogFacet(id: "category_id", label: "分类", options: categories)) }
        let sorts = data.object("sort_info").items("sort_items").map {
            FolderOption(id: $0.text("sort_type"), label: $0.text("text"))
        }
        if !sorts.isEmpty { facets.append(CatalogFacet(id: "sort_type", label: "排序", options: sorts)) }
        return CatalogPage(
            title: info.text("title"), summary: joined(info.text("sub_title"), info.text("summary")), items: entries,
            more: page * 20 < content.int("count"), facets: facets)
    }
}

extension BiliService {
    private func channelPage(_ uid: Int, tab: ChannelSection, page: Int, filters: [String: String]) async throws
        -> CatalogPage
    {
        let mid = String(uid)
        let pn = String(page)
        var result = CatalogPage(title: tab.rawValue)
        switch tab {
        case .article:
            let data = try await request(
                "/x/v2/space/article", ["vmid": mid, "pn": pn, "ps": "10"], host: "app.bilibili.com"
            ).object("data")
            if page == 1 {
                result.items = data.items("lists").compactMap { row -> CatalogRow? in
                    guard row.int("id") > 0 else { return nil }
                    let key = "rl" + row.text("id")
                    return CatalogRow(
                        key, "文集 · " + row.text("name"), row.text("summary"), row.text("image_url"),
                        .child(.browse(.articles, key)))
                }
            }
            result.items += data.items("item").compactMap(articleRow)
            result.more = page * 10 < data.int("count")
        case .audio:
            let data = try await request(
                "/audio/music-service/web/song/upper",
                ["uid": mid, "pn": pn, "ps": "20", "order": "1", "web_location": "333.1387"]
            ).object("data")
            result.items = data.items("data").compactMap { row in
                guard row.int("id") > 0 else { return nil }
                let song = "au" + row.text("id")
                let info = row.object("statistic")
                let raw = row.int("ctime")
                let date =
                    raw > 0
                    ? Date(timeIntervalSince1970: Double(raw) / (raw > 1_000_000_000_000 ? 1000 : 1)).formatted(
                        date: .abbreviated, time: .omitted) : ""
                var result = CatalogRow(
                    song, row.text("title"),
                    joined(
                        row.text("uname"), date, info.isEmpty ? "" : countText(info.int("play")) + " 次播放",
                        info.isEmpty ? "" : countText(info.int("comment")) + " 评论"),
                    row.text("cover"), .child(.browse(.music, song)))
                var item = Video(
                    id: "au:" + row.text("id"), title: row.text("title"), cover: https(row.text("cover")),
                    author: row.text("uname"), duration: row.int("duration"))
                item.mid = uid
                result.track = item
                return result
            }
            result.more = page < data.int("pageCount")
        case .course: return try await courseListings(mid: uid, page: page, favorites: false)
        case .coins, .likes, .comics, .pgc:
            let path: String
            switch tab {
            case .coins: path = "coinarc"
            case .likes: path = "likearc"
            case .comics: path = "comic"
            default: path = "bangumi"
            }
            var query = ["vmid": mid, "pn": pn, "ps": "20"]
            if tab == .comics {
                query.merge([
                    "qn": "32", "version": "8.43.0", "build": "8430300", "platform": "android", "mobi_app": "android",
                ]) { _, new in new }
            }
            let data = try await request("/x/v2/space/" + path, query, host: "app.bilibili.com").object("data")
            result.items = data.items("item").compactMap { row in
                let id = row.text("param")
                let title = row.text("title")
                let image = row.text("cover")
                guard !title.isEmpty else { return nil }
                if tab == .comics {
                    let notes = joined(
                        row.text("author"), row.text("styles"), row.text("label"), row.text("publish_time_text"))
                    guard row.int("param") > 0 else { return nil }
                    return CatalogRow(
                        "comic" + id, title, notes, image,
                        .present(.comic(row.int("param"), title, notes, https(image))))
                }
                if tab == .pgc {
                    guard var ref = Video.pgc(row.text("uri")) ?? Video.pgc("ss" + id) else { return nil }
                    ref.title = title
                    ref.cover = https(image)
                    let label = row.text("label")
                    if !label.isEmpty { ref.spaceInfo = SpaceVideoInfo(badge: label) }
                    return CatalogRow(ref.id, title, label, image, .video(ref))
                }
                if var pgc = Video.pgc(row.text("uri")) {
                    pgc.title = title
                    pgc.cover = https(image)
                    return CatalogRow(pgc.id, title, row.text("publish_time_text"), image, .video(pgc))
                }
                if let video = Video.space(row) { return clipRow(video) }
                guard row.int("param") > 0 else { return nil }
                return CatalogRow(id, title, clockText(Double(row.int("duration"))), image, .aid(row.int("param")))
            }
            result.more = page * 20 < data.int("count")
        case .series:
            let data = try await request(
                "/x/polymer/web-space/seasons_series_list", ["mid": mid, "page_num": pn, "page_size": "10"]
            ).object("data").object("items_lists")
            for isSeason in [true, false] {
                let rows = data.items(isSeason ? "seasons_list" : "series_list")
                for item in rows {
                    let meta = item.object("meta")
                    let key = isSeason ? "season_id" : "series_id"
                    let id = meta.int(key)
                    guard id > 0 else { continue }
                    let summary = (isSeason ? "合集" : "系列") + " · " + meta.text("total") + " 个视频"
                    result.items.append(
                        CatalogRow(
                            key + String(id), meta.text("name"), summary, meta.text("cover"),
                            .child(.playlist(uid, id, isSeason))))
                }
            }
            result.more = page * 10 < data.object("page").int("total")
        case .guardList:
            let data = try await request(
                "/xlive/app-ucenter/v1/guard/MainGuardCardAll", ["ruid": mid, "page": pn, "page_size": "20"],
                host: "api.live.bilibili.com", referer: "https://live.bilibili.com/"
            ).object("data")
            result.items = data.items("guard_top_list").compactMap { row in
                guard row.int("uid") > 0 else { return nil }
                let title = [1: "总督", 2: "提督", 3: "舰长"][row.int("guard_level")] ?? "大航海"
                return CatalogRow(
                    row.text("uid"), row.text("username"), title, row.text("face"), .route(.author(row.int("uid"))))
            }
            result.more = data.int("has_more") == 1
        case .supporters:
            var params = ["up_mid": mid, "pn": pn, "ps": "100", "mobi_app": "web", "web_location": "333.1196"]
            params["privilege_type"] = filters["privilege_type"]
            let data = try await request("/x/upower/up/member/rank/v2", params).object("data")
            let options = data.items("level_info").map {
                FolderOption(id: $0.text("privilege_type"), label: $0.text("name"))
            }
            if !options.isEmpty {
                result.facets = [CatalogFacet(id: "privilege_type", label: "档位", options: options)]
            }
            result.items = data.items("rank_info").compactMap { row in
                if row.int("mid") == 0 { return nil }
                return CatalogRow(
                    row.text("mid"), row.text("nickname"), row.text("day") + " 天", row.text("avatar"),
                    .route(.author(row.int("mid"))))
            }
            result.more = result.items.count == 100
        case .shop:
            return try await shopPage(mid, after: Int(filters["searchAfter"] ?? "") ?? 0)
        }
        return result
    }
}
