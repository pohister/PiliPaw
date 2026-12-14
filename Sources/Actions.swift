import Foundation

extension Video {
    static func spaceDuration(_ value: String) -> Int {
        let pieces = value.split(omittingEmptySubsequences: false) { $0 == ":" || $0 == "：" }
        guard pieces.count <= 3 else { return 0 }
        var seconds = 0
        for (index, piece) in pieces.enumerated() {
            guard let n = Int(piece), n >= 0, n < 10_000_000_000, index == 0 || n < 60 else { return 0 }
            seconds = seconds * 60 + n
        }
        return seconds < 10_000_000_000 ? seconds : 0
    }

    // The web archive list uses length/created, a playlist uses duration/pubdate
    // and nested statistics, and app channels may only expose an archive ID.
    static func space(_ entry: Object) -> Video? {
        var row = entry
        if !row.text("bvid").hasPrefix("BV"), !row.text("bv_id").hasPrefix("BV") {
            if let bv = identifier(in: row.text("uri")) {
                row["bvid"] = bv
            } else if case .video(let bv)? = SocialLink.archive(row.int("aid") > 0 ? row.int("aid") : row.int("param")) {
                row["bvid"] = bv
            }
        }
        let duration = row.text("duration")
        let useLength = duration.isEmpty || duration == "0" || duration == "-1"
        row["duration"] = spaceDuration(useLength ? row.text("length") : duration)
        guard var video = Video(row) else { return nil }
        if video.aid == nil && row.int("param") > 0 { video.aid = row.int("param") }
        if video.cid == 0 { video.cid = row.int("first_cid") }

        let stat = row.object("stat")
        func count(_ input: String) -> Int? {
            guard row.int("stat_hidden") == 0, let n = Int(input), n >= 0 else { return nil }
            return n
        }
        let views = stat.text("view").isEmpty ? row.text("play") : stat.text("view")
        let plays = row.int("hide_click") == 0 ? count(views) : nil
        let danmaku = [stat.text("danmaku"), row.text("video_review"), row.text("danmaku")].first { !$0.isEmpty }
        let date = [row.int("created"), row.int("pubdate")].first { $0 > 0 }
        let dateText = row.text("publish_time_text")
        var badge = row.items("badges").map { $0.text("text") }.first { !$0.isEmpty }
        if row.int("is_lesson_video") == 1 || row.int("is_pugv") == 1 { badge = "课堂" }
        else if row.int("is_charging_arc") == 1 { badge = "充电专属" }
        else if row.int("is_union_video") == 1 || row.int("is_cooperation") == 1 { badge = "合作" }
        video.views = plays ?? 0
        video.spaceInfo = SpaceVideoInfo(
            published: date, danmaku: count(danmaku ?? ""),
            comments: count(stat.text("reply").isEmpty ? row.text("comment") : stat.text("reply")),
            views: plays, badge: badge, publishedText: dateText.isEmpty ? nil : dateText)
        return video
    }
}

struct Engagement {
    var liked = false
    var following = false
    var favorite = false
    var coins = 0
    var seasonFollowed = false
    var followStatus = 0
    var watchLater: Bool?
}

struct LiveLine: Identifiable {
    let id: String
    let author: String
    let text: String
    let color: Int
}

enum VoteTarget: Hashable {
    case video(Int)
    case post(String)
    case comment(type: Int, oid: Int, id: Int)
    case bullet(cid: Int, id: String)

    func submit(using api: BiliService, user: Int, like: Bool, on: Bool) async throws {
        switch self {
        case .video(let aid): try await api.submit(.like(aid, on), user: user)
        case .post(let id):
            _ = try await api.request("/x/dynamic/feed/dyn/thumb", ["platform": "web"],
                                      referer: "https://t.bilibili.com/", user: user, json: PostChange.likeBody(id, on))
        case .comment(let type, let oid, let id):
            try await api.submit(.replyVote(oid, id, like, on), user: user, replyType: type)
        case .bullet(let cid, let id): try await api.submit(.dmLike(cid, id, on), user: user)
        }
    }
}

enum Interaction {
    case like(Int, Bool)
    case coin(Int, Int)
    case triple(Int)
    case later(Video, Bool)
    case follow(Int, Int)
    case chase(String, Bool)
    case followStatus(Int, Int)
    case episodeTriple(Int)
    case comment(Int, Int, Int, String)
    case replyVote(Int, Int, Bool, Bool)
    case deleteReply(Int, Int)
    case pinReply(Int, Int, Int, Bool)
    case danmaku(String, Int, Int, String, Int, Int, fontSize: Int = 25)
    case liveMessage(String, String, mode: Int = 1, color: Int = 0xffffff)
    case dmLike(Int, String, Bool)
    case favorite([Int], Set<Int>, Set<Int>)
    case folder(Int?, String, String, Bool, String)
    case removeFolder(Int)
    case collectFolder(Int)
    case uncollect(Int, Bool)
    case orderFolders([Int])
    case orderItems(Int, [String])
    case progress(Video, Part, Int)
    case clearRecords([Int])
    case deleteLater([Int])
    case transferLater([Int], target: Int, move: Bool)
    case cleanLater(Int)
    case removeHistory([String])
    case pauseHistory(Bool)
    case privateMessage(Int, String)

    func payload(user: Int) throws -> (String, [String: String]) {
        switch self {
        case .like(let aid, let on):
            return ("/x/web-interface/archive/like", ["aid": "\(aid)", "like": on ? "1" : "2"])
        case .coin(let aid, let amount):
            return ("/x/web-interface/coin/add", ["aid": "\(aid)", "multiply": "\(amount)", "select_like": "0"])
        case .triple(let aid):
            return ("/x/web-interface/archive/like/triple", ["aid": "\(aid)"])
        case .later(let video, let add):
            if add { return ("/x/v2/history/toview/add", ["bvid": video.id]) }
            guard let aid = video.aid else { throw ClientError("缺少视频编号") }
            return try Interaction.deleteLater([aid]).payload(user: user)
        case .transferLater(let ids, let target, let move):
            guard !ids.isEmpty, ids.allSatisfy({ $0 > 0 }), target > 0 else { throw ClientError("视频或收藏夹编号无效") }
            var fields = ["tar_media_id": String(target), "resources": ids.map(String.init).joined(separator: ","), "platform": "web"]
            if !move { fields["mid"] = String(user) }
            return ("/x/v2/history/toview/" + (move ? "move" : "copy"), fields)
        case .cleanLater(let type):
            guard type == 1 || type == 2 else { throw ClientError("清理范围无效") }
            return ("/x/v2/history/toview/clear", ["clean_type": String(type)])
        case .removeHistory(let keys):
            guard !keys.isEmpty, keys.allSatisfy({ $0.range(of: #"^(archive|live|pgc|article|article-list|cheese)_[1-9][0-9]*$"#, options: .regularExpression) != nil })
            else { throw ClientError("历史记录编号无效") }
            return ("/x/v2/history/delete", ["kid": keys.joined(separator: ",")])
        case .pauseHistory(let pause):
            return ("/x/v2/history/shadow/set", ["switch": String(pause), "jsonp": "jsonp"])
        case .deleteLater(let aids):
            return ("/x/v2/history/toview/v2/dels", ["resources": aids.map(String.init).joined(separator: ",")])
        case .follow(let mid, let action):
            return (
                "/x/relation/modify",
                ["fid": "\(mid)", "act": "\(action)", "re_src": "11", "gaia_source": "web_main"]
            )
        case .followStatus(let id, let status):
            guard id > 0 && (1...3).contains(status) else { throw ClientError("分集或状态无效") }
            return ("/pgc/web/follow/status/update", ["season_id":String(id), "status":String(status)])
        case .episodeTriple(let id):
            guard id > 0 else { throw ClientError("缺少番剧分集编号") }
            return ("/pgc/season/episode/like/triple", ["ep_id":String(id)])
        case .chase(let id, let on):
            return ("/pgc/web/follow/" + (on ? "add" : "del"), ["season_id": String(id.dropFirst(2))])
        case .comment(let aid, let root, let parent, let text):
            var params = ["type": "1", "oid": "\(aid)", "message": text, "plat": "1"]
            if root > 0 {
                params["root"] = "\(root)"
                params["parent"] = "\(parent)"
            }
            return ("/x/v2/reply/add", params)
        case .replyVote(let aid, let rid, let like, let on):
            return (
                "/x/v2/reply/" + (like ? "action" : "hate"),
                ["type": "1", "oid": "\(aid)", "rpid": "\(rid)", "action": on ? "1" : "0"]
            )
        case .pinReply(let type, let oid, let id, let pin):
            return ("/x/v2/reply/top", ["type":String(type), "oid":String(oid), "rpid":String(id), "action":pin ? "1":"0"])
        case .deleteReply(let aid, let rid):
            return ("/x/v2/reply/del", ["type": "1", "oid": "\(aid)", "rpid": "\(rid)"])
        case .danmaku(let bv, let cid, let ms, let text, let mode, let color, let fontSize):
            return (
                "/x/v2/dm/post",
                [
                    "type": "1", "oid": "\(cid)", "bvid": bv, "progress": "\(ms)", "msg": text, "mode": "\(mode)",
                    "color": "\(color)", "fontsize": "\(fontSize)", "pool": "0",
                    "rnd": "\(Int(Date().timeIntervalSince1970 * 1e6))",
                ]
            )
        case .dmLike(let cid, let id, let on):
            return ("/x/v2/dm/thumbup/add", ["op": on ? "1" : "2", "dmid": id, "oid": "\(cid)", "platform": "web_player"])
        case .liveMessage(let room, let text, let mode, let color):
            return (
                "/msg/send",
                [
                    "roomid": room, "msg": text, "color": "\(color)", "bubble": "0", "mode": "\(mode)", "fontsize": "25",
                    "rnd": "\(Int(Date().timeIntervalSince1970))",
                ]
            )
        case .favorite(let ids, let added, let deleted):
            return (
                "/x/v3/fav/resource/batch-deal",
                [
                    "resources": ids.map { "\($0):2" }.joined(separator: ","),
                    "add_media_ids": added.sorted().map(String.init).joined(separator: ","),
                    "del_media_ids": deleted.sorted().map(String.init).joined(separator: ","),
                ]
            )
        case .folder(let id, let title, let intro, let privacy, let cover):
            var fields = ["title": title, "intro": intro, "privacy": privacy ? "1" : "0", "cover": cover]
            if let id { fields["media_id"] = "\(id)" }
            return ("/x/v3/fav/folder/" + (id == nil ? "add" : "edit"), fields)
        case .collectFolder(let id):
            return ("/x/v3/fav/folder/fav", ["media_id": "\(id)", "platform": "web"])
        case .uncollect(let id, let season):
            return season
                ? ("/x/v3/fav/season/unfav", ["season_id": "\(id)", "platform": "web"])
                : ("/x/v3/fav/folder/unfav", ["media_id": "\(id)"])
        case .orderFolders(let ids):
            return ("/x/v3/fav/folder/sort", ["sort": ids.map(String.init).joined(separator: ",")])
        case .orderItems(let folder, let operations):
            return (
                "/x/v3/fav/resource/sort", ["media_id": String(folder), "sort": operations.joined(separator: ",")]
            )
        case .removeFolder(let id):
            return ("/x/v3/fav/folder/del", ["media_ids": "\(id)", "platform": "web"])
        case .progress(let video, let part, let time):
            var params = [
                "bvid": part.bvid ?? video.id, "cid": "\(part.id)", "type": video.season ? "4" : "3",
                "played_time": "\(time)",
            ]
            if let ep = part.episode {
                params["epid"] = "\(ep)"
                params["sid"] = String(video.id.dropFirst(2))
                if let kind = video.seasonType { params["sub_type"] = "\(kind)" }
            }
            return ("/x/click-interface/web/heartbeat", params)
        case .clearRecords(let ids):
            return ("/x/v2/history/delete", ["kid": ids.map { "archive_\($0)" }.joined(separator: ",")])
        case .privateMessage(let receiver, let text):
            let content = try JSONEncoder().encode(["content": text])
            return (
                "/web_im/v1/web_im/send_msg",
                [
                    "msg[sender_uid]": "\(user)", "msg[receiver_id]": "\(receiver)",
                    "msg[receiver_type]": "1", "msg[msg_type]": "1", "msg[msg_status]": "0",
                    "msg[dev_id]": UUID().uuidString,
                    "msg[timestamp]": "\(Int(Date().timeIntervalSince1970))",
                    "msg[content]": String(decoding: content, as: UTF8.self),
                    "msg[new_face_version]": "1", "mobi_app": "web", "build": "0",
                ]
            )
        }
    }
}

extension BiliService {
    @discardableResult func submit(_ action: Interaction, user: Int, replyType: Int = 1,
                                   onTriple: (@MainActor @Sendable (TripleReceipt) -> Void)? = nil,
                                   extras: ReplyExtras? = nil, submitted: (@Sendable (ReplyArchive) -> Void)? = nil) async throws -> String? {
        let (path, params) = try action.payload(user: user)
        switch action {
        case .comment(let oid, let root, _, let message):
            var fields = params
            fields["type"] = String(replyType)
            if let extras {
                let additional = try await extras.fields(message: message, api: self, user: user)
                fields.merge(additional) { _, new in new }
            }
            let data = try await request(path, form: fields, user: user).object("data")
            let id = max(data.int("rpid"), data.object("reply").int("rpid"))
            if id > 0 {
                let row = ReplyArchive(id: id, type: replyType, oid: oid, root: root, message: message, when: Date())
                submitted?(row)
                do { try ReplyArchive.add(row, user: user) } catch { return "评论已提交，本机记录保存失败 · " + error.localizedDescription }
            } else {
                return "站点已接收，未返回评论编号，请勿重复提交"
            }
        case .deleteReply(_, let id), .replyVote(_, let id, _, _):
            var fields = params
            fields["type"] = String(replyType)
            _ = try await request(path, form: fields, user: user)
            if case .deleteReply = action {
                do { try ReplyArchive.remove(id, user: user) }
                catch { return "公开评论已删除，本机记录更新失败 · " + error.localizedDescription }
            }
        case .triple, .episodeTriple:
            let referer: String
            if case .episodeTriple(let id) = action { referer = "https://www.bilibili.com/bangumi/play/ep" + String(id) }
            else { referer = "https://www.bilibili.com/" }
            let root = try await request(path, referer: referer, form: params, user: user)
            let data = root.object("data").isEmpty ? root.object("result") : root.object("data")
            let receipt = TripleReceipt(data)
            await onTriple?(receipt)
            return receipt.warning
        case .liveMessage(let room, _, _, _):
            _ = try await request(
                path, ["web_location": "444.8"], signed: true, host: "api.live.bilibili.com",
                referer: "https://live.bilibili.com/" + room, form: params, user: user)
        case .privateMessage:
            _ = try await request(
                path, ["web_location": "333.1296"], signed: true, host: "api.vc.bilibili.com",
                referer: "https://message.bilibili.com/", form: params, user: user)
        case .follow(let mid, _):
            _ = try await request(
                path, referer: "https://space.bilibili.com/\(mid)/dynamic", form: params, user: user)
        default:
            _ = try await request(path, form: params, user: user)
        }
        return nil
    }

    func engagement(_ video: Video, aid: Int, episode: Int? = nil) async throws -> Engagement {
        if video.season {
            let data = try await request(
                "/pgc/view/web/season/user/status", ["season_id": String(video.id.dropFirst(2))])
            let flags = data.object("result").isEmpty ? data.object("data") : data.object("result")
            var result = Engagement(seasonFollowed: flags.int("follow") == 1, followStatus: flags.int("follow_status"))
            if let episode {
                let community = try await request("/pgc/season/episode/community", ["ep_id":String(episode)]).object("data")
                result.liked = community.int("like") == 1
                result.favorite = community.int("favorite") == 1
                result.coins = community.int("coin_number")
            }
            return result
        }
        let data = try await request("/x/web-interface/archive/relation", ["bvid": video.id, "aid": "\(aid)"]).object(
            "data")
        return Engagement(
            liked: data.int("like") == 1, following: data.int("attention") == 1, favorite: data.int("favorite") == 1,
            coins: data.int("coin"), watchLater: (data["watch_later"] as? NSNumber)?.boolValue ?? (data["toview"] as? NSNumber)?.boolValue)
    }

    func weeklyIssues() async throws -> [WeeklyIssue] {
        try await request("/x/web-interface/popular/series/list").object("data").items("list").compactMap {
            guard $0.int("number") > 0 else { return nil }
            return WeeklyIssue(id: $0.int("number"), name: $0.text("name"), subject: $0.text("subject").decodingHTMLEntities())
        }
    }

    func liveLines(_ room: String) async throws -> [LiveLine] {
        let data = try await request(
            "/xlive/web-room/v1/dM/gethistory", ["roomid": room], host: "api.live.bilibili.com",
            referer: "https://live.bilibili.com/" + room)
        return data.object("data").items("room").compactMap { entry in
            let text = entry.text("text")
            guard !text.isEmpty else { return nil }
            let speaker = entry.object("user")
            let id =
                entry.text("id_str").isEmpty
                ? speaker.text("uid") + entry.object("check_info").text("ts") + text : entry.text("id_str")
            return LiveLine(
                id: id, author: speaker.object("base").text("name"), text: text,
                color: entry.int("text_color") > 0 ? entry.int("text_color") : 0xffffff)
        }
    }

    func space(_ mid: Int, search: String, page: Int) async throws -> [Video] {
        if page == 1 { try await loadPage(URL(string: "https://space.bilibili.com/\(mid)/video")!) }
        let data = try await request(
            "/x/space/wbi/arc/search",
            [
                "mid": "\(mid)", "ps": "30", "pn": "\(page)", "keyword": search, "order": "pubdate",
                "web_location": "333.1387",
            ], signed: true, referer: "https://space.bilibili.com/\(mid)/video"
        ).object("data")
        if !data.text("v_voucher").isEmpty { throw ClientError("请在哔哩哔哩完成验证") }
        return data.object("list").items("vlist").compactMap(Video.space)
    }

    func tags(_ aid: Int) async throws -> [String] {
        try await request("/x/tag/archive/tags", ["aid": "\(aid)"]).items("data").map { $0.text("tag_name") }
    }

    func card(_ mid: Int) async throws -> Object {
        try await request("/x/web-interface/card", ["mid": "\(mid)"]).object("data")
    }

    func messages(_ mid: Int, before: String = "") async throws -> [Object] {
        var params = [
            "talker_id": "\(mid)", "session_type": "1", "size": "30", "sender_device_id": "1", "build": "0",
            "mobi_app": "web", "web_location": "333.1296",
        ]
        if !before.isEmpty { params["end_seqno"] = before }
        return try await request(
            "/svr_sync/v1/svr_sync/fetch_session_msgs", params, signed: true, host: "api.vc.bilibili.com",
            referer: "https://message.bilibili.com/"
        ).object("data").items("messages")
    }
}
