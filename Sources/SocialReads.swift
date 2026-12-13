import Foundation

struct SocialFeed {
    static let features =
        "itemOpusStyle,listOnlyfans,opusBigCover,onlyfansVote,decorationCard,onlyfansAssetsV2,forwardListHidden,ugcDelete,onlyfansQaCard,commentsNewVersion,avatarAutoTheme,sunflowerStyle,cardsEnhance,eva3CardOpus,eva3CardVideo,eva3CardComment,eva3CardVote,eva3CardUser"
    static let detailFeatures =
        "itemOpusStyle,opusBigCover,onlyfansVote,endFooterHidden,decorationCard,onlyfansAssetsV2,ugcDelete,onlyfansQaCard,editable,opusPrivateVisible,avatarAutoTheme,sunflowerStyle,cardsEnhance,eva3CardOpus,eva3CardVideo,eva3CardComment,eva3CardVote,eva3CardUser"
}

private let chatHost = "api.vc.bilibili.com"
private let chatReferer = "https://message.bilibili.com/"
private let messageQuery = ["build": "0", "mobi_app": "web", "web_location": "333.1365"]

extension BiliService {
    private func chatFields(_ user: Int) throws -> [String: String] {
        let url = URL(string: "https://api.vc.bilibili.com/")!
        let cookies = session.configuration.httpCookieStorage?.cookies(for: url) ?? []
        guard user > 0, cookies.contains(where: { $0.name == "DedeUserID" && $0.value == String(user) }),
            let token = cookies.first(where: { $0.name == "bili_jct" })?.value, !token.isEmpty
        else { throw ClientError("请重新登录以查看消息设置") }
        return ["mobi_app": "web", "build": "0", "csrf": token, "csrf_token": token]
    }
    func chatHistory(_ mid: Int, before cursor: String, group: Bool, user: Int) async throws -> [Object] {
        let transport = session
        _ = try chatFields(user)
        let result = try await group ? groupMessages(mid, before: cursor) : messages(mid, before: cursor)
        guard transport === session else { throw CancellationError() }
        return result
    }
    func socialPush(_ mid: Int, user: Int) async throws -> Object {
        var fields = try chatFields(user)
        fields["talker_uid"] = String(mid)
        return try await request(
            "/link_setting/v1/link_setting/get_session_ss", fields, host: chatHost, referer: chatReferer
        ).object("data")
    }
    func socialMute(_ mid: Int, user: Int) async throws -> Object {
        var fields = try chatFields(user)
        fields["own_uid"] = String(user)
        fields["uids_str"] = String(mid)
        return try await request(
            "/link_setting/v1/link_setting/get_msg_dnd", fields, host: chatHost, referer: chatReferer
        ).object("data")
    }
    func socialUnread(privateMessages: Bool) async throws -> Object {
        if privateMessages {
            var fields = messageQuery
            fields["unread_type"] = "0"
            return try await request(
                "/session_svr/v1/session_svr/single_unread", fields, host: chatHost, referer: chatReferer
            ).object("data")
        }
        return try await request("/x/msgfeed/unread", messageQuery, referer: chatReferer).object("data")
    }
    func socialSessions(cursor: String = "", inbox: SocialInbox = .recent) async throws -> Object {
        let params = inbox.query(cursor: cursor)
        return try await request(
            "/session_svr/v1/session_svr/get_sessions", params, signed: true, host: chatHost, referer: chatReferer
        ).object("data")
    }
    func socialCharacters(business: String) async throws -> [Object] {
        let data = try await request("/x/emote/user/panel/web", ["business": business, "web_location": "333.1245"])
            .object("data")
        return data.items("packages").filter { !$0.items("emote").isEmpty }
    }

    func socialDetail(_ id: String, plainStyle: Bool = false) async throws -> Object {
        let features =
            plainStyle
            ? SocialFeed.detailFeatures.replacingOccurrences(of: "itemOpusStyle,", with: "") : SocialFeed.detailFeatures
        var fields = [
            "id": id, "timezone_offset": "-480", "features": features, "gaia_source": "Athena",
            "web_location": "333.1330",
            "x-bili-device-req-json": "{\"platform\":\"web\",\"device\":\"pc\",\"spmid\":\"333.1330\"}",
        ]
        let url = URL(string: "https://api.bilibili.com/")!
        if let cookies = session.configuration.httpCookieStorage?.cookies(for: url),
            let csrf = cookies.first(where: { $0.name == "bili_jct" })?.value, !csrf.isEmpty
        {
            fields["csrf"] = csrf
        }
        return try await request("/x/polymer/web-dynamic/v1/detail", fields, referer: "https://t.bilibili.com/" + id)
            .object("data")
    }
    func socialFeed(mid: Int? = nil, tab: String = "all", cursor: String = "", creator: Int? = nil) async throws -> Object {
        var params = ["features": SocialFeed.features]
        if let mid {
            params["offset"] = cursor
            params["host_mid"] = String(mid)
            params["platform"] = "web"
            params["web_location"] = "333.1387"
            params["timezone_offset"] = "-480"
            params["x-bili-device-req-json"] = "{\"platform\":\"web\",\"device\":\"pc\",\"spmid\":\"333.1387\"}"
            return try await request(
                "/x/polymer/web-dynamic/v1/feed/space", params, signed: true,
                referer: "https://space.bilibili.com/\(mid)/dynamic"
            ).object("data")
        }
        if !cursor.isEmpty { params["offset"] = cursor }
        if let creator { params["host_mid"] = String(creator) }
        else { params["type"] = tab }
        return try await request("/x/polymer/web-dynamic/v1/feed/all", params, referer: "https://t.bilibili.com/")
            .object("data")
    }
    func socialTopics(keyword: String = "", page: Int = 1) async throws -> Object {
        // The publication picker serves recommendations for an empty query as well.
        var params = ["keywords": keyword, "content": "", "web_location": "333.1365"]
        if page == 1 {
            params["page_num"] = "1"
            params["page_size"] = "20"
        } else {
            params["offset"] = String(20 * (page - 1))
        }
        return try await request(
            "/x/topic/pub/search", params, host: "app.bilibili.com", referer: "https://t.bilibili.com/"
        ).object("data")
    }
    func socialMentions(_ keyword: String = "") async throws -> Object {
        var params = ["web_location": "333.1365"]
        if !keyword.isEmpty { params["keyword"] = keyword }
        return try await request("/x/polymer/web-dynamic/v1/mention/search", params).object("data")
    }
}
