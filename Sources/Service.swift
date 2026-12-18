import CryptoKit
import Foundation

actor BiliService {
    static let shared = BiliService()
    static let agent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
    private(set) var session: URLSession
    init(session: URLSession? = nil) { self.session = session ?? Self.makeSession() }
    private var preparedPages = [URL: TimeInterval]()
    private final class Read {
        let work: Task<(Data, URLResponse), Error>
        var clients = 0
        init(_ work: Task<(Data, URLResponse), Error>) { self.work = work }
    }
    private struct ReadKey: Hashable {
        let url: URL?
        let referer: String?
    }
    private var reads = [ReadKey: Read]()
    private func fetch(_ req: URLRequest, using transport: URLSession) async throws -> (Data, URLResponse) {
        guard req.httpMethod == "GET", req.url?.lastPathComponent != "update_ack" else {
            // A refresh after a write must not join a read started before it.
            defer { if transport === session { reads.removeAll() } }
            return try await transport.data(for: req)
        }
        let id = ReadKey(url: req.url, referer: req.value(forHTTPHeaderField: "Referer"))
        let read: Read
        if let existing = reads[id] {
            read = existing
        } else {
            read = Read(Task { try await transport.data(for: req) })
            reads[id] = read
        }
        read.clients += 1
        return try await withTaskCancellationHandler {
            defer { if reads[id] === read { reads[id] = nil } }
            return try await read.work.value
        } onCancel: {
            Task { await self.stopReading(id, read) }
        }
    }
    private func stopReading(_ id: ReadKey, _ read: Read) {
        guard reads[id] === read else { return }
        read.clients -= 1
        if read.clients == 0 {
            read.work.cancel()
            reads[id] = nil
        }
    }
    func loadPage(_ url: URL) async throws {
        // Warm-up HTML establishes cookies. Never cache a signed media URL or a user response here.
        let now = ProcessInfo.processInfo.systemUptime
        if let last = preparedPages[url], now - last < 60 { return }
        let transport = session
        let (_, response) = try await fetch(URLRequest(url: url), using: transport)
        try Task.checkCancellation()
        guard transport === session else { throw CancellationError() }
        guard let status = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(status) else {
            throw ClientError("网页加载失败（HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)）")
        }
        preparedPages = preparedPages.filter { now - $0.value < 60 }
        preparedPages[url] = now
    }

    private var key = ""
    private var keyDate = Date.distantPast
    private static func makeSession(cookies: [HTTPCookie] = []) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        for cookie in cookies where cookie.domain == "bilibili.com" || cookie.domain.hasSuffix(".bilibili.com") {
            config.httpCookieStorage?.setCookie(cookie)
        }
        config.timeoutIntervalForRequest = 16
        config.httpAdditionalHeaders = ["User-Agent": agent, "Referer": "https://www.bilibili.com/"]
        return URLSession(configuration: config)
    }

    func useWebSession(_ cookies: [HTTPCookie]) {
        reads.removeAll()
        preparedPages.removeAll()
        session.invalidateAndCancel()
        session = Self.makeSession(cookies: cookies)
        key = ""
    }

    private func encode(_ string: String) -> String {
        string.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~")))
            ?? ""
    }

    func prepared(
        _ path: String, _ params: [String: String] = [:], signed: Bool = false,
        host: String = "api.bilibili.com",
        referer: String? = nil, form: [String: String]? = nil, user: Int? = nil, json: Data? = nil
    ) async throws -> URLRequest {
        var fields = params
        if signed {
            if key.isEmpty || Date().timeIntervalSince(keyDate) > 6 * 3600 { _ = try await account() }
            guard !key.isEmpty else { throw ClientError("无法获得视频接口参数，请刷新后重试") }
            fields["wts"] = String(Int(Date().timeIntervalSince1970))
            fields = fields.mapValues { String($0.filter { !"!'()*".contains($0) }) }
        }
        var query = fields.keys.sorted().map { encode($0) + "=" + encode(fields[$0]!) }.joined(separator: "&")
        if signed {
            let digest = Insecure.MD5.hash(data: Data((query + key).utf8))
            query += "&w_rid=" + digest.map { String(format: "%02x", $0) }.joined()
        }
        guard let url = URL(string: "https://" + host + path + "?" + query) else {
            throw ClientError("请求地址无效")
        }
        var req = URLRequest(url: url)
        if let referer { req.setValue(referer, forHTTPHeaderField: "Referer") }
        if form != nil || json != nil {
            let cookies = session.configuration.httpCookieStorage?.cookies(for: url) ?? []
            guard let user, user > 0,
                cookies.contains(where: { $0.name == "DedeUserID" && $0.value == String(user) }),
                let csrf = cookies.first(where: { $0.name == "bili_jct" })?.value, !csrf.isEmpty,
                cookies.contains(where: { $0.name == "SESSDATA" && !$0.value.isEmpty })
            else {
                throw ClientError("登录已失效或账号已切换，请重新登录")
            }
            req.httpMethod = "POST"
            if let json {
                req.url = url.appending(queryItems: [URLQueryItem(name: "csrf", value: csrf)])
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                req.httpBody = json
            } else if var form {
                form["csrf"] = csrf
                form["csrf_token"] = csrf
                req.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
                req.httpBody = Data(
                    form.keys.sorted().map { encode($0) + "=" + encode(form[$0]!) }.joined(separator: "&").utf8)
            }
            req.setValue(
                "https://" + (URL(string: referer ?? "")?.host ?? "www.bilibili.com"), forHTTPHeaderField: "Origin")
        }
        return req
    }

    func request(
        _ path: String, _ params: [String: String] = [:], signed: Bool = false,
        acceptGuest: Bool = false, host: String = "api.bilibili.com",
        referer: String? = nil, form: [String: String]? = nil, user: Int? = nil, json: Data? = nil
    ) async throws -> Object {
        let transport = session
        let req = try await prepared(
            path, params, signed: signed, host: host, referer: referer, form: form, user: user, json: json)
        try Task.checkCancellation()
        guard transport === session else { throw CancellationError() }
        let (data, response) = try await fetch(req, using: transport)
        if req.httpMethod == "GET" { try Task.checkCancellation() }
        guard transport === session else { throw CancellationError() }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw ClientError("哔哩哔哩请求失败（HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)）")
        }
        guard let root = try JSONSerialization.jsonObject(with: data) as? Object, root["code"] != nil else {
            throw ClientError("哔哩哔哩返回的数据格式不正确")
        }
        let code = root.int("code")
        if code != 0 && !(acceptGuest && code == -101) {
            if code == -101 { throw ClientError("请先登录哔哩哔哩账号") }
            if code == -403 { key = "" }
            if code == -352 { throw ClientError("哔哩哔哩需要进一步验证，请登录后重试（-352）") }
            throw ClientError("\(root.text("message"))（\(code)）")
        }
        return root
    }

    func account() async throws -> Profile? {
        let data = try await request("/x/web-interface/nav", acceptGuest: true).object("data")
        let image = data.object("wbi_img")
        let keys = ["img_url", "sub_url"].compactMap {
            URL(string: image.text($0))?.deletingPathExtension().lastPathComponent
        }
        let bytes = Array(keys.joined().utf8)
        // Same WBI query format as PiliPlus' wbi_sign.dart.
        let order = [
            46, 47, 18, 2, 53, 8, 23, 32, 15, 50, 10, 31, 58, 3, 45, 35, 27, 43, 5, 49, 33, 9, 42, 19, 29, 28, 14, 39,
            12, 38, 41, 13,
        ]
        if bytes.count >= 64 {
            key = String(decoding: order.map { bytes[$0] }, as: UTF8.self)
            keyDate = Date()
        }
        guard data.int("mid") > 0 else { return nil }
        return Profile(name: data.text("uname"), avatar: https(data.text("face")), mid: data.int("mid"))
    }

    func feed(
        _ section: SectionID, query: String, page: Int, cursor: String?, folder: Int?,
        order: String, user: Int? = nil, category: String = "0", span: String = "0", keyword: String = "", recommendation: String = "web"
    ) async throws -> Page {
        let index = String(page)
        var rows: [Object]
        var next: String? = String(page + 1)
        if !query.isEmpty {
            let data = try await request(
                "/x/web-interface/wbi/search/type",
                [
                    "keyword": query, "page": index, "page_size": "20", "search_type": "video",
                    "platform": "pc", "order": order, "tids": category, "duration": span, "web_location": "1430654",
                ], signed: true, referer: "https://search.bilibili.com/video?keyword=" + encode(query)
            ).object("data")
            if !data.text("v_voucher").isEmpty { throw ClientError("搜索需要在哔哩哔哩完成验证，请登录后重试") }
            rows = data.items("result")
            if page >= data.int("numPages") { next = nil }
        } else {
            switch section {
            case .live:
                if category != "0" { return try await liveChannel(page: page, parent: category, area: span) }
                return try await liveFeed(page: page)
            case .series, .film, .documentary, .cartoon, .tv, .variety:
                return try await seasons(page: page, category: section.seasonCategory!, order: order, ascending: span == "1")
            case .followingAnime, .followingFilms:
                guard let user else { throw ClientError("请登录后查看追番追剧") }
                let data = try await request(
                    "/x/space/bangumi/follow/list",
                    [
                        "vmid": String(user),
                        "type": section == .followingAnime ? "1" : "2", "pn": index, "ps": "24",
                    ]
                ).object("data")
                let series = data.items("list").compactMap { row -> Video? in
                    guard row.int("season_id") > 0 else { return nil }
                    return Video(
                        id: "ss" + row.text("season_id"), title: row.text("title"), cover: https(row.text("cover")),
                        author: row.text("progress"))
                }
                return Page(videos: series, next: page * 24 < data.int("total") ? String(page + 1) : nil)
            case .weekly:
                var number = category
                if number == "0" {
                    let list = try await weeklyIssues()
                    guard let latest = list.first else { throw ClientError("暂无周刊") }
                    number = String(latest.id)
                }
                let pageURL = "https://www.bilibili.com/v/popular/weekly?num=" + number
                try await loadPage(URL(string: pageURL)!)
                rows = try await request(
                    "/x/web-interface/popular/series/one", ["number": number], signed: true, referer: pageURL
                ).object("data").items("list")
                next = nil
            case .precious:
                rows = try await request("/x/web-interface/popular/precious").object("data").items("list")
                next = nil
            case .home:
                if recommendation == "app" {
                    let data = try await request("/x/v2/feed/index", [
                        "idx":String(page - 1), "column":"2", "pull":page == 1 ? "true" : "false",
                        "fourk":"1", "fnval":"976", "fnver":"0", "force_host":"2",
                        "c_locale":"zh_CN", "s_locale":"zh_CN", "platform":"macos"
                    ], host: "app.bilibili.com").object("data")
                    let videos = data.items("items").compactMap(Video.appRecommendation)
                    guard !videos.isEmpty else { throw ClientError("App 推荐源没有返回可用视频，可在设置中改用网页或桌面推荐") }
                    return Page(videos: RecommendationRules().apply(videos), next: next)
                }
                let desktop = recommendation == "desktop"
                let fields = desktop ? [
                    "ps":"24", "plat":"1", "feed_version":"V1", "fresh_idx":String(page - 1),
                    "fresh_type":page == 1 ? "0" : "4", "x_num":"3", "y_num":"4",
                    "pc_wx_install":"0", "pc_wx_gm_install":"0"
                ] : [
                    "ps":"24", "fresh_idx":index, "fresh_idx_1h":index, "feed_version":"V8",
                    "fresh_type":page == 1 ? "3":"4", "homepage_ver":"1", "web_location":"1430650"
                ]
                let data = try await request("/x/web-interface/wbi/index/top/feed/rcmd", fields, signed: true).object("data")
                rows = data.items("item").filter { $0.text("goto") == "av" }
            case .hot:
                let data = try await request("/x/web-interface/popular", ["pn": index, "ps": "30"]).object("data")
                rows = data.items("list")
                if data["no_more"] as? Bool == true { next = nil }
            case .ranking:
                if let season = SeasonCategory.all.first(where: { $0.rankingID == category }) {
                    let anime = season.section == .series
                    let result = try await request(
                        anime ? "/pgc/web/rank/list" : "/pgc/season/rank/web/list",
                        ["day": "3", "season_type": String(season.id)], signed: true
                    ).object(anime ? "result" : "data")
                    let videos = result.items("list").compactMap { row -> Video? in
                        guard row.int("season_id") > 0 else { return nil }
                        return Video(id: "ss" + row.text("season_id"), title: row.text("title"), cover: https(row.text("cover")),
                                     author: row.object("new_ep").text("index_show"), views: row.object("stat").int("view"))
                    }
                    return Page(videos: videos, next: nil)
                }
                let pageURL = "https://www.bilibili.com/v/popular/rank/all"
                try await loadPage(URL(string: pageURL)!)
                let data = try await request(
                    "/x/web-interface/ranking/v2", ["rid": category, "type": "all"],
                    signed: true, referer: pageURL
                ).object("data")
                rows = data.items("list")
                next = nil
            case .favorites:
                guard let folder else { return Page(videos: [], next: nil) }
                let data = try await request(
                    "/x/v3/fav/resource/list",
                    [
                        "media_id": String(folder), "pn": index, "ps": "20", "platform": "web",
                        "order": ["mtime", "view", "pubtime"].contains(order) ? order : "mtime", "keyword": keyword,
                    ]
                ).object("data")
                rows = data.items("medias")
                if data["has_more"] as? Bool != true { next = nil }
            case .later:
                let data = try await request(
                    "/x/v2/history/toview/web",
                    [
                        "pn": index, "ps": "30", "viewed": category == "2" ? "2" : "0", "key": keyword, "asc": order == "asc" ? "true" : "false", "need_split": "true",
                        "web_location": "333.881",
                    ], signed: true
                ).object("data")
                rows = data.items("list")
                if rows.count < 30 { next = nil }
            case .history:
                let type = HistoryKind(rawValue: category) ?? .all
                if !keyword.isEmpty {
                    let data = try await request(
                        "/x/web-interface/history/search",
                        ["keyword": keyword, "pn": index, "ps": "30", "business": type.serverType]
                    ).object("data")
                    rows = data.items("list")
                    if rows.count < 30 { next = nil }
                    break
                }
                let parts = cursor?.components(separatedBy: ",") ?? []
                var query = ["ps": "30", "type": type.serverType]
                if parts.count == 3 {
                    query["max"] = parts[0]
                    query["view_at"] = parts[1]
                    query["business"] = parts[2]
                }
                let data = try await request("/x/web-interface/history/cursor", query).object("data")
                rows = data.items("list")
                let c = data.object("cursor")
                next = c.int("view_at") > 0 ? ["max", "view_at", "business"].map(c.text).joined(separator: ",") : nil
            case .saved, .downloads, .subscriptions:
                return Page(videos: [], next: nil)
            }
        }
        if section == .history && query.isEmpty {
            let type = HistoryKind(rawValue: category) ?? .all
            return Page(videos: rows.compactMap { type.video($0) }, next: rows.isEmpty ? nil : next)
        }
        let home = section == .home && query.isEmpty
        let videos = home ? rows.compactMap(Video.recommendation) : rows.compactMap(Video.init)
        if !rows.isEmpty && videos.isEmpty && next == nil && ![.favorites, .later].contains(section) { throw ClientError("这页没有可播放的普通视频") }
        return Page(videos: home ? RecommendationRules().apply(videos) : videos, next: rows.isEmpty ? nil : next)
    }

    func folders(mid: Int, aid: Int? = nil) async throws -> [Folder] {
        var params = ["up_mid": String(mid)]
        if let aid {
            params["rid"] = String(aid)
            params["type"] = "2"
        }
        let data = try await request("/x/v3/fav/folder/created/list-all", params).object("data")
        return data.items("list").map {
            Folder(
                id: $0.int("id"), title: $0.text("title"), selected: $0.int("fav_state") == 1,
                privateFolder: $0.int("attr") & 1 != 0, intro: $0.text("intro"), cover: $0.text("cover"))
        }
    }

    // A multi-page video's stat.view is shared by all pages. Keep the scope
    // visible, and prefer a page's own count when the server supplies one.
    static func episodeStats(_ page: Object, parent: Object, scope: String) -> EpisodeStats {
        let local = page.object("stat")
        let total = parent.object("stat")
        let views = [local.text("view"), local.text("views"), page.text("play")].compactMap(Int.init).first { $0 >= 0 }
        let shared = [total.text("view"), total.text("views")].compactMap(Int.init).first { $0 >= 0 }
        let count = Int(local.text("danmaku")) ?? (scope.isEmpty ? Int(total.text("danmaku")) : nil)
        return EpisodeStats(
            views: views ?? shared, danmaku: count, scope: views == nil ? scope : "",
            published: [page.int("pub_time"), page.int("ctime"), parent.int("pubdate")].first { $0 > 0 } ?? 0,
            badge: page.text("badge"))
    }

    static func collection(_ data: Object, author: String) -> [CollectionEntry] {
        let episodes = data.object("ugc_season").items("sections").flatMap { $0.items("episodes") }
        var list = [CollectionEntry]()
        for ep in episodes where ep.text("bvid").hasPrefix("BV") {
            let arc = ep.object("arc")
            let pages = ep.items("pages")
            let multi = pages.count > 1
            let title = ep.text("title").isEmpty ? arc.text("title") : ep.text("title")
            let owner = arc.object("author")
            for (offset, page) in (pages.isEmpty ? [ep.object("page")] : pages).enumerated() {
                var stats = episodeStats(page, parent: arc, scope: multi ? "全稿" : "")
                if ep.int("attribute") == 8 { stats.badge = "充电专属" }
                let frame = page.text("first_frame")
                let partName = page.text("part")
                var video = Video(
                    id: ep.text("bvid"), title: multi ? "\(title) · P\(offset + 1) \(partName)" : title,
                    cover: https(!frame.isEmpty && (multi || arc.text("pic").isEmpty) ? frame : arc.text("pic")),
                    author: owner.text("name").isEmpty ? author : owner.text("name"),
                    views: stats.views ?? 0,
                    duration: multi || page.int("duration") > 0 ? page.int("duration") : arc.int("duration"))
                video.cid = page.int("cid") > 0 ? page.int("cid") : ep.int("cid")
                video.aid = [ep.int("aid"), arc.int("aid")].first { $0 > 0 }
                if owner.int("mid") > 0 { video.mid = owner.int("mid") }
                list.append(CollectionEntry(video: video, stats: stats))
            }
        }
        return list
    }

    func detail(_ bvid: String) async throws -> Detail {
        let data = try await request("/x/web-interface/view", ["bvid": bvid]).object("data")
        guard let video = Video(data) else { throw ClientError("视频不存在或暂不可用") }
        let pages = data.items("pages")
        let parts = pages.enumerated().map { index, entry in
            let frame = entry.text("first_frame")
            return Part(id: entry.int("cid"), name: entry.text("part"), duration: entry.int("duration"),
                        cover: frame.isEmpty ? video.cover : https(frame),
                        stats: Self.episodeStats(entry, parent: data, scope: "全稿"),
                        page: pages.count > 1 ? index + 1 : nil)
        }
        guard !parts.isEmpty else { throw ClientError("没有找到可用分集") }
        return Detail(
            video: video, aid: data.int("aid"), summary: data.text("desc"), parts: parts,
            avatar: https(data.object("owner").text("face")), counts: .read(data.object("stat")),
            published: data.int("pubdate"), creators: VideoCreator.team(data),
            collection: Self.collection(data, author: video.author))
    }

    func followedCreators(_ ids: [Int]) async throws -> Set<Int> {
        let relations = try await request("/x/relation/relations", ["fids": ids.map(String.init).joined(separator: ",")])
            .object("data")
        return Set(ids.filter { [2, 6].contains(relations.object(String($0)).int("attribute")) })
    }

    func videoCounts(_ aid: Int) async throws -> VideoCounts {
        let data = try await request("/x/web-interface/view", ["aid": String(aid)]).object("data")
        guard data.int("aid") == aid, !data.object("stat").isEmpty else { throw ClientError("该视频暂无互动数据") }
        return .read(data.object("stat"))
    }

    // The web-only count differs from the all-client total. Large totals may
    // already contain units (e.g. "1.2万+"), so keep the service's display text.
    func watchingNow(aid: Int, cid: Int) async throws -> String? {
        guard aid > 0, cid > 0 else { return nil }
        let data = try await request("/x/player/online/total", [
            "aid": String(aid), "cid": String(cid),
            "ts": String(Int(ceil(Date().timeIntervalSince1970 / 30))),
        ]).object("data")
        let total = data.text("total").trimmingCharacters(in: .whitespacesAndNewlines)
        guard data.object("show_switch")["total"] as? Bool != false,
              !total.isEmpty, !total.hasPrefix("-") else { return nil }
        return total
    }

    private var requestedQuality: String {
        let value = UserDefaults.standard.integer(forKey: "quality")
        return [125, 126, 127].contains(value) ? String(value) : "120"
    }

    func sources(_ bvid: String, cid: Int, preferHEVC: Bool, language: String? = nil) async throws -> [Source] {
        var params = [
            "bvid": bvid, "cid": String(cid), "qn": requestedQuality, "fnval": "4048", "fourk": "1", "fnver": "0",
            "web_location": "1315873", "platform": "pc",
        ]
        if let language { params["cur_language"] = language }
        let data = try await request("/x/player/wbi/playurl", params, signed: true).object("data")
        var tracks = try parseStreams(data, preferHEVC: preferHEVC)
        let dubs = Dubbing.choices(data)
        for i in tracks.indices {
            tracks[i].dubs = dubs
            tracks[i].language = data.text("cur_language")
        }
        return tracks
    }

    nonisolated static func audioRows(_ dash: Object) -> [Object] {
        var rows = dash.items("audio")
        for key in ["flac", "dolby"] {
            let group = dash.object(key)
            if let row = group["audio"] as? Object { rows.append(row) }
            else { rows += group.items("audio") }
        }
        return rows
    }

    func parseStreams(_ data: Object, preferHEVC: Bool) throws -> [Source] {
        let dash = data.object("dash")
        func tracks(_ rows: [Object], key: String) -> [MediaTrack] {
            var ids = Set<Int>()
            return rows.compactMap { row in
                let primary = row.text("baseUrl").isEmpty ? row.text("base_url") : row.text("baseUrl")
                let backups = (row["backupUrl"] ?? row["backup_url"]) as? [String] ?? []
                var routes = [String]()
                for raw in [primary] + backups {
                    let candidate = https(raw)
                    guard let url = URL(string: candidate), url.scheme == "https", url.host != nil, !routes.contains(candidate) else { continue }
                    routes.append(candidate)
                }
                let id = row.int(key)
                guard !routes.isEmpty, ids.insert(id).inserted else { return nil }
                return MediaTrack(id: id, codec: row.text("codecs"), bandwidth: row.int("bandwidth"), routes: routes,
                                  frameRate: row.text("frameRate").isEmpty ? row.text("frame_rate") : row.text("frameRate"))
            }
        }
        let audio = tracks(Self.audioRows(dash), key: "id").sorted { $0.bandwidth > $1.bandwidth }
        let chosen = UserDefaults.standard.integer(forKey: "audioFormat")
        let selected = audio.first { $0.id == chosen && chosen != 0 } ?? audio.first
        let names = [
            16: "360P", 32: "480P", 64: "720P", 74: "720P 60", 80: "1080P", 112: "1080P+", 116: "1080P 60",
            120: "4K", 125: "HDR", 126: "杜比视界", 127: "8K",
        ]
        let grouped = Dictionary(grouping: dash.items("video")) { $0.int("id") }
        let codecOrder = UserDefaults.standard.bool(forKey: "preferAV1") ? [13, 12, 7] : (preferHEVC ? [12, 7, 13] : [7, 12, 13])
        let streams = grouped.keys.sorted(by: >).compactMap { quality -> Source? in
            guard let rows = grouped[quality] else { return nil }
            let variants = tracks(rows, key: "codecid").sorted {
                (codecOrder.firstIndex(of: $0.id) ?? 3) < (codecOrder.firstIndex(of: $1.id) ?? 3)
            }
            guard let track = variants.first, let path = track.routes.first else { return nil }
            return Source(id: quality, label: names[quality] ?? "\(rows.first?.int("height") ?? 0)P", video: path,
                          audio: selected?.routes.first, codec: track.codec, frameRate: track.frameRate,
                          routes: track.routes, audioTracks: audio, videoTracks: variants)
        }
        if streams.isEmpty, let item = data.items("durl").first, !item.text("url").isEmpty {
            let q = data.int("quality")
            return [
                Source(
                    id: q, label: names[q] ?? "默认", video: https(item.text("url")), audio: nil, codec: "",
                    frameRate: "")
            ]
        }
        guard !streams.isEmpty else { throw ClientError("当前账号无可用视频流，请检查登录状态和播放权限") }
        return streams
    }

    func related(_ bvid: String) async throws -> [RelatedVideo] {
        let videos = try await request("/x/web-interface/archive/related", ["bvid": bvid])
            .items("data").compactMap(RelatedVideo.init)
        let rules = RecommendationRules()
        guard rules.active && rules.related else { return videos }
        return videos.filter { rules.permits($0.video) }
    }

    func comments(_ aid: Int, page: Int, sort: Int = 2, root: Int = 0, type: Int = 1) async throws -> [Comment] {
        try await commentPage(aid, page: page, sort: sort, root: root, type: type).rows
    }

    func commentPage(_ aid: Int, page: Int, sort: Int, root: Int, type: Int) async throws -> CommentPage {
        let data = try await request(
            root == 0 ? "/x/v2/reply" : "/x/v2/reply/reply",
            [
                "type": String(type), "oid": String(aid), "root": String(root), "sort": String(sort),
                "pn": String(page),
                "ps": "20",
            ]
        ).object("data")
        let uploader = data.object("upper").int("mid")
        let replies = data.items("replies")
        var rows = replies.map { Comment.parse($0, uploader: uploader) }
        let pinned = data.object("top").object("upper")
        if root == 0 && page == 1 && pinned.int("rpid") > 0 {
            var comment = Comment.parse(pinned, uploader: uploader)
            comment.pinned = true
            rows.removeAll { $0.id == comment.id }
            rows.insert(comment, at: 0)
        }
        // A moderated page can be short, and a pinned reply can add a row.
        // Use the server's cursor before looking at the unpinned payload size.
        let cursor = data.object("page")
        let size = cursor.int("size"), count = cursor.int("count")
        let next: Bool?
        if size > 0, cursor["count"] != nil {
            let current = cursor["num"] == nil ? page : cursor.int("num")
            next = current == page && count > 0 && page <= (count - 1) / size
        } else {
            next = replies.count >= 20 ? nil : false
        }
        return CommentPage(rows: rows, more: next)
    }

    func subtitles(_ bvid: String, cid: Int) async throws -> [Subtitle] {
        try await playbackData(bvid, cid: cid).0
    }
    func playbackData(_ bvid: String, cid: Int) async throws -> ([Subtitle], [Cue], Int) {
        let data = try await request("/x/player/wbi/v2", ["bvid": bvid, "cid": String(cid)], signed: true).object(
            "data")
        let chapters = data.items("view_points").map {
            Cue(start: Double($0.int("from")), end: Double($0.int("to")), text: $0.text("content"))
        }
        var seen = Set<String>()
        let tracks: [Subtitle] = data.object("subtitle").items("subtitles").compactMap {
            let url = https($0.text("subtitle_url"))
            guard url.hasPrefix("https://"), seen.insert(url).inserted else { return nil }
            return Subtitle.parse($0, id: url)
        }
        return (tracks, chapters, data.object("interaction").int("graph_version"))
    }

    func cues(_ subtitle: Subtitle) async throws -> [Cue] {
        guard let url = URL(string: subtitle.id), url.scheme == "https" else { throw ClientError("字幕地址无效") }
        let (data, response) = try await session.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200, data.count <= 8 * 1024 * 1024 else {
            throw ClientError("无法读取字幕文件")
        }
        return try Cue.read(data)
    }

    func danmaku(_ cid: Int) async throws -> [Bullet] {
        guard let url = URL(string: "https://comment.bilibili.com/\(cid).xml") else { throw ClientError("弹幕地址无效") }
        let (data, response) = try await session.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw ClientError("弹幕请求失败") }
        return try DanmakuParser.parse(data)
    }
}

extension BiliService {
    private func liveFeed(page: Int) async throws -> Page {
        let root = try await request(
            "/room/v1/room/get_user_recommend", ["page": String(page), "page_size": "24"],
            host: "api.live.bilibili.com", referer: "https://live.bilibili.com/")
        let rows = root.items("data").compactMap { row -> Video? in
            guard row.int("roomid") > 0 else { return nil }
            let cover = row.text("user_cover").isEmpty ? row.text("system_cover") : row.text("user_cover")
            return Self.liveCard(row, cover: cover, following: false)
        }
        return Page(videos: rows, next: rows.count >= 24 ? String(page + 1) : nil)
    }

    func liveSource(_ video: Video, quality: Int? = nil) async throws -> Source {
        let selected = quality ?? (UserDefaults.standard.object(forKey: "liveQuality") as? Int ?? 10000)
        let id = String(video.id.dropFirst(5))
        let data = try await request(
            "/xlive/web-room/v2/index/getRoomPlayInfo",
            [
                "room_id": id, "protocol": "0,1", "format": "0,1,2", "codec": "0,1",
                "platform": "web", "ptype": "8", "qn": String(selected),
            ], host: "api.live.bilibili.com", referer: "https://live.bilibili.com/" + id
        ).object("data")
        guard data.int("live_status") == 1 else { throw ClientError("该直播间当前未开播") }
        let play = data.object("playurl_info").object("playurl")
        let formats = play.items("stream").flatMap { $0.items("format") }
        for format in formats where ["flv", "ts", "fmp4"].contains(format.text("format_name")) {
            for codec in format.items("codec") {
                let routes = codec.items("url_info").compactMap { mirror -> String? in
                    let candidate = https(mirror.text("host") + codec.text("base_url") + mirror.text("extra"))
                    guard let url = URL(string: candidate), url.scheme == "https", url.host != nil else { return nil }
                    return candidate
                }
                guard let location = routes.first else { continue }
                let qn = codec.int("current_qn")
                let accepted = Set(codec["accept_qn"] as? [Int] ?? [])
                let qualities = play.items("g_qn_desc").compactMap { item -> LiveQuality? in
                    guard accepted.isEmpty || accepted.contains(item.int("qn")) else { return nil }
                    return LiveQuality(id: item.int("qn"), title: item.text("desc"))
                }
                let name = qualities.first { $0.id == qn }?.title ?? "直播"
                return Source(id: qn, label: name, video: location, audio: nil, codec: codec.text("codec_name"),
                              frameRate: "", routes: routes, liveQualities: qualities)
            }
        }
        throw ClientError("当前账号没有可用的直播流")
    }

    private func seasons(page: Int, category: SeasonCategory, order: String, ascending: Bool) async throws -> Page {
        let root = try await request(
            "/pgc/season/index/result",
            [
                "season_type": String(category.id), "page": String(page), "pagesize": "24", "type": "1",
                "order": category.order(order), "sort": ascending && order != "4" ? "1" : "0",
            ])
        let data = root.object("data").isEmpty ? root.object("result") : root.object("data")
        let rows = data.items("list").compactMap { row -> Video? in
            guard row.int("season_id") > 0 else { return nil }
            return Video(
                id: "ss" + row.text("season_id"), title: row.text("title"), cover: https(row.text("cover")),
                author: row.text("index_show"))
        }
        return Page(videos: rows, next: data.int("has_next") == 1 ? String(page + 1) : nil)
    }

    func seriesDetail(_ video: Video) async throws -> Detail {
        let params =
            video.requestedEpisode.map { ["ep_id": String($0)] } ?? ["season_id": String(video.id.dropFirst(2))]
        let root = try await request("/pgc/view/web/season", params)
        let data = root.object("result").isEmpty ? root.object("data") : root.object("result")
        let parts = data.items("episodes").compactMap { ep -> Part? in
            guard ep.int("cid") > 0, ep.int("id") > 0 else { return nil }
            let name = [ep.text("title"), ep.text("long_title")].filter { !$0.isEmpty }.joined(separator: "  ")
            return Part(
                id: ep.int("cid"), name: name, duration: ep.int("duration") / 1000,
                episode: ep.int("id"), bvid: ep.text("bvid"), aid: ep.int("aid"),
                cover: https(ep.text("cover").isEmpty ? data.text("cover") : ep.text("cover")),
                stats: Self.episodeStats(ep, parent: data, scope: "全季"))
        }
        guard let first = parts.first else { throw ClientError("当前番剧或影片暂无可播放的分集") }
        var info = video
        if let ep = video.requestedEpisode {
            guard let target = parts.first(where: { $0.episode == ep }), data.int("season_id") > 0 else {
                throw ClientError("番剧中没有找到指定分集")
            }
            info.id = "ss" + data.text("season_id")
            info.requestedEpisode = nil
            info.cid = target.id
        }
        info.seasonType = data.int("type")
        if !data.text("title").isEmpty { info.title = data.text("title") }
        if !data.text("cover").isEmpty { info.cover = https(data.text("cover")) }
        let up = data.object("up_info")
        if !up.text("uname").isEmpty { info.author = up.text("uname") }
        if up.int("mid") > 0 { info.mid = up.int("mid") }
        info.views = data.object("stat").int("views")
        return Detail(
            video: info, aid: first.aid ?? 0, summary: data.text("evaluate"), parts: parts,
            avatar: https(up.text("avatar")), collection: Self.collection(data, author: video.author))
    }

    func episodeSources(_ ep: Int, cid: Int, preferHEVC: Bool) async throws -> [Source] {
        let root = try await request(
            "/pgc/player/web/v2/playurl",
            [
                "ep_id": String(ep), "cid": String(cid), "qn": requestedQuality, "fnval": "4048", "fourk": "1",
                "fnver": "0",
            ])
        let data = root.object("result").isEmpty ? root.object("data") : root.object("result")
        let stream = data.object("video_info")
        if stream.isEmpty || stream.int("is_drm") == 1 {
            throw ClientError("此集需要相应的播放权限或受保护的播放环境")
        }
        let cuts: [Cue] = stream.items("clip_info_list").compactMap { row in
            let kind = row.text("clipType").isEmpty ? row.text("clip_type") : row.text("clipType")
            guard ["CLIP_TYPE_OP", "CLIP_TYPE_ED"].contains(kind), row.int("end") > row.int("start") else {
                return nil
            }
            return Cue(
                start: Double(row.int("start")), end: Double(row.int("end")),
                text: kind == "CLIP_TYPE_OP" ? "片头" : "片尾")
        }
        return try parseStreams(stream, preferHEVC: preferHEVC).map { source in
            var item = source
            item.cuts = cuts
            return item
        }
    }
}

struct StreamArea: Identifiable {
    let id: String
    let title: String
    let children: [Folder]
}
extension BiliService {
    func trending() async throws -> [String] {
        let data = try await request("/x/v2/search/trending/ranking", ["limit": "20"]).object("data")
        return data.items("list").map { $0.text("keyword") }.filter { !$0.isEmpty }
    }
    func liveAreas() async throws -> [StreamArea] {
        let root = try await request(
            "/room/v1/Area/getList", ["show_pinyin": "1"],
            host: "api.live.bilibili.com", referer: "https://live.bilibili.com/")
        return root.items("data").map { area in
            StreamArea(
                id: area.text("id"), title: area.text("name"),
                children: area.items("list").map {
                    Folder(id: $0.int("id"), title: $0.text("name"))
                })
        }
    }
    func liveChannel(page: Int, parent: String, area: String) async throws -> Page {
        let following = parent == "following"
        let host = "api.live.bilibili.com"
        let size = following ? 9 : 30
        let data: Object
        if following {
            data = try await request(
                "/xlive/web-ucenter/user/following",
                ["page": "\(page)", "page_size": "\(size)", "ignoreRecord": "1", "hit_ab": "true"],
                host: host, referer: "https://live.bilibili.com/"
            ).object("data")
        } else {
            data = try await request(
                "/room/v3/area/getRoomList",
                [
                    "parent_area_id": parent, "area_id": area, "page": "\(page)", "page_size": "\(size)",
                    "platform": "web", "sort_type": "online",
                ], host: host, referer: "https://live.bilibili.com/"
            ).object("data")
        }
        let list = data.items("list")
        let rows = list.compactMap { row -> Video? in
            guard row.int("roomid") > 0, !following || row.int("live_status") == 1 else { return nil }
            let cover =
                ["cover", "room_cover", "user_cover", "system_cover"].map(row.text).first { !$0.isEmpty } ?? ""
            return Self.liveCard(row, cover: cover, following: following)
        }
        let more = !list.isEmpty && page * size < data.int(following ? "live_count" : "count")
        return Page(videos: rows, next: more ? String(page + 1) : nil)
    }

    private static func liveCard(_ row: Object, cover: String, following: Bool) -> Video {
        var video = Video(id: "live:" + row.text("roomid"), title: row.text("title"), cover: https(cover),
                          author: row.text("uname"), views: row.int("online"))
        if row.int("uid") > 0 { video.mid = row.int("uid") }
        video.applyRecommendationLabels(row)
        if following { video.followedCreator = true }
        return video
    }
}
