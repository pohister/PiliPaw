import SwiftUI

/// Article cards supplied by Opus and the older editor use different shapes.
/// Resolve each card once while parsing the response, off the UI thread.
struct ArticleReference: Equatable {
    enum Kind: String {
        case video = "视频"
        case post = "图文"
        case creator = "UP 主"
        case vote = "投票"
        case music = "音频"
        case shop = "商品"
        case live = "直播"
        case reply = "评论"
        case toy = "互动"
        case article = "专栏"
        case unknown = "链接"
        case removed = "已失效"
        var icon: String {
            switch self {
            case .video: "play.rectangle"
            case .post, .article: "doc.richtext"
            case .creator: "person.crop.circle"
            case .vote: "chart.bar"
            case .music: "music.note"
            case .shop: "bag"
            case .live: "dot.radiowaves.left.and.right"
            case .reply: "text.bubble"
            case .toy: "gamecontroller"
            case .unknown: "link"
            case .removed: "exclamationmark.triangle"
            }
        }
    }
    let kind: Kind
    let title: String
    let caption: String
    let image: String
    let destination: URL?
    static func cards(_ row: Object) -> [Self] {
        let oid = row.text("oid")
        for key in [
            "ugc", "common", "live", "opus", "vote", "music", "goods", "eva3_video", "eva3_opus", "eva3_user",
            "eva3_toy", "eva3_vote", "eva3_comment", "item_null",
        ] {
            guard let record = row[key] as? Object, !record.isEmpty else { continue }
            if key == "goods" {
                return record.items("items").map { Self(key, $0, oid: $0.text("id")) }
            }
            return [Self(key, record, oid: oid)]
        }
        return []
    }
    init(_ key: String, _ outer: Object, oid: String = "") {
        let data = key.hasPrefix("eva3_") ? outer.object("info") : outer
        let category: Kind
        switch key {
        case "ugc", "eva3_video", "video-card": category = .video
        case "opus", "eva3_opus": category = .post
        case "eva3_user": category = .creator
        case "vote", "eva3_vote", "vote-card": category = .vote
        case "music": category = .music
        case "goods", "goods-card", "mall-card": category = .shop
        case "live", "live-card": category = .live
        case "eva3_comment": category = .reply
        case "eva3_toy": category = .toy
        case "article-card": category = .article
        case "item_null": category = .removed
        default: category = .unknown
        }
        kind = category
        let user = data.object("user")
        func first(_ items: String...) -> String { items.first { !$0.isEmpty } ?? "" }
        let label = first(
            data.text("title"), user.text("name"), data.text("name"), data.text("link_show_text"), data.text("text"),
            data.text("alt"), data.text("desc"), data.text("content"))
        let reference = first(data.text("id"), data.text("id_str"), oid)
        title = label.isEmpty ? category.rawValue + (reference.isEmpty ? "" : " · " + reference) : label
        let old = key.hasSuffix("-card")
        let cover = first(
            user.text("face"), data.text("cover"), data.text("poster"), data.items("pics").first?.text("src") ?? "",
            old ? data.text("url") : "")
        image = BiliService.catalogImageURL(cover)?.absoluteString ?? ""
        let raw = first(data.text("jump_url"), data.text("jump_uri"), outer.text("resource_url"), data.text("uri"))
        var link = ArticleRun.url(raw)
        var details = [String]()
        func numeric(_ text: String, _ prefix: String = "") -> Int? {
            let suffix =
                (!prefix.isEmpty && text.lowercased().hasPrefix(prefix)) ? String(text.dropFirst(prefix.count)) : text
            guard let n = Int(suffix), n > 0 else { return nil }
            return n
        }
        switch category {
        case .creator:
            if user.int("mid") > 0 { link = URL(string: "https://space.bilibili.com/" + user.text("mid")) }
            details = [data.text("follower"), data.text("like"), data.text("desc")]
        case .vote:
            if let n = numeric(first(data.text("vote_id"), reference)) {
                link = URL(string: "piliplus-vote://show/\(n)")
            }
            if let n = Int(data.text("join_num")) { details = [countText(n) + " 人参与"] }
        case .reply:
            details = [data.object("source").text("desc")]
        case .video:
            if data.int("epid") > 0 {
                link = URL(string: "https://www.bilibili.com/bangumi/play/ep" + data.text("epid"))
            } else if link == nil {
                if let bv = Video.identifier(in: data.text("bvid")) ?? Video.identifier(in: reference) {
                    link = URL(string: "https://www.bilibili.com/video/" + bv)
                } else if let aid = numeric(first(data.text("avid"), reference), "av") {
                    link = URL(string: "bilibili://video/\(aid)")
                }
            }
            details = [data.object("video_ts").text("duration_text"), data.text("desc_second")]
            details += data.items("stat_infos").map { $0.text("text") }
        case .post:
            if link == nil, let id = numeric(first(data.text("opus_id"), reference)) {
                link = URL(string: "https://www.bilibili.com/opus/\(id)")
            }
            details = [
                data.text("badge"), data.text("author_name"), data.text("content"), data.text("view"),
                data.text("reply"),
            ]
            if let views = Int(data.text("stat_view")) { details.append(countText(views) + " 阅读") }
        case .shop: details = [data.text("price"), data.text("brief"), data.text("jump_desc")]
        case .toy: details = [data.object("up").text("name"), data.text("stat_text")]
        case .live:
            details = [data.int("live_state") == 1 ? "正在直播" : "", data.text("desc_first"), data.text("desc_second")]
            if link == nil, let room = numeric(reference) { link = URL(string: "bilibili://live/\(room)") }
        case .music:
            details = [data.text("label")]
            if link == nil, let sid = numeric(reference, "au") {
                link = URL(string: "https://www.bilibili.com/audio/au\(sid)")
            }
        case .article:
            if let cv = numeric(reference, "cv") { link = URL(string: "https://www.bilibili.com/read/cv\(cv)") }
        case .removed:
            link = nil
            details = [oid]
        case .unknown: details = [data.text("desc1"), data.text("desc2"), data.text("label")]
        }
        caption = details.filter { !$0.isEmpty && $0 != label }.joined(separator: " · ")
        destination = link
    }
}
struct ArticleReferenceView: View {
    let card: ArticleReference
    @Environment(\.openURL) private var openURL
    var body: some View {
        Button {
            if let link = card.destination { openURL(link) }
        } label: {
            HStack(spacing: 12) {
                if !card.image.isEmpty {
                    if card.kind == .creator {
                        Avatar(url: card.image, diameter: 56)
                    } else {
                        Cover(url: card.image, width: 256)
                            .frame(width: card.kind == .video || card.kind == .live ? 116 : 68, height: 68)
                            .clipShape(.rect(cornerRadius: 8))
                    }
                }
                VStack(alignment: .leading, spacing: 5) {
                    Label(card.kind.rawValue, systemImage: card.kind.icon).font(.caption).foregroundStyle(Color.bili)
                    Text(card.title).font(.headline).lineLimit(2)
                    if !card.caption.isEmpty {
                        Text(card.caption).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                Spacer()
                if card.destination != nil { Image(systemName: "chevron.right").foregroundStyle(.tertiary) }
            }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 12)).contentShape(Rectangle())
        }.hoverButtons(.plain).disabled(card.destination == nil)
    }
}
