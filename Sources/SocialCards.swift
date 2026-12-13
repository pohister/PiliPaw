import SwiftUI

struct SocialCardAction {
    var title: String
    var subtitle: String = ""
    var link: SocialLink?
    var cover: String = ""
    var source: String = ""
    var albumID: String = ""
}
struct SocialMessageCard {
    let label: String
    let title: String
    let detail: String
    let images: [String]
    let fields: [(String, String)]
    let actions: [SocialCardAction]
    var audioURL: URL? = nil
    var subscription: SocialSubscription? = nil
    var summary: String {
        ([title, detail] + fields.map { $0.1 } + actions.map(\.title)).filter { !$0.isEmpty }.joined(separator: "\n")
    }
    static func image(_ raw: String) -> String? {
        let clean = https(raw)
        guard let url = URL(string: clean), url.scheme == "https", url.host?.hasSuffix(".hdslb.com") == true else {
            return nil
        }
        return clean
    }
    static func decode(_ raw: String) -> Object? {
        guard !raw.isEmpty else { return nil }
        return (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? Object
    }

    init?(_ type: Int, info: Object, sender: Int = 0) {
        guard ![1, 2, 5, 6].contains(type), !info.isEmpty else { return nil }
        let id = info.int("id")
        let main = info.text("main_title")
        var heading = main.isEmpty ? info.text("title") : main
        let owner = info.text("author")
        var name = "分享"
        var body = [String]()
        var pics = [String]()
        var links = [SocialCardAction]()
        var target: SocialLink?
        var source = ""
        var album = ""
        let bvid = info.text("bvid").isEmpty ? nil : Video.identifier(in: info.text("bvid"))
        func addAction(_ title: String, _ raw: String) {
            guard !raw.isEmpty else { return }
            links.append(SocialCardAction(title: title.isEmpty ? "查看详情" : title, link: SocialLink(raw), source: raw))
        }
        let rich = info.object("paragraph").object("text").items("nodes")
        let extraText = ["content", "text", "desc", "description", "reply_content"].map(info.text).filter {
            !$0.isEmpty
        }
        switch type {
        case 3:
            name = "语音"
            let audio = info.text("audio_url").isEmpty ? info.text("url") : info.text("audio_url")
            if let safe = Self.image(audio) { audioURL = URL(string: safe) }
            let seconds = info.int("duration")
            body = [seconds > 0 ? clockText(Double(seconds)) : "", audioURL == nil ? "当前消息没有可播放的站内音频" : ""]
        case 4, 7:
            pics = [info.text("thumb")]
            if type == 4 { source = info.text("url") }
            switch info.int("source") {
            case 2:
                name = "相簿"
                album = id > 0 ? String(id) : ""
            case 4:
                name = "直播"
                if id > 0 { target = .video("live:\(id)") }
            case 5, 9:
                name = "视频"
                target = bvid.map(SocialLink.video) ?? SocialLink.archive(id)
            case 6:
                name = "专栏"
                if id > 0 { target = .article(id) }
            case 7, 17:
                name = "番剧"
                if id > 0 { target = .video("ss\(id)") }
            case 11:
                name = "动态"
                if id > 0 { target = .post(String(id)) }
            case 16:
                name = "番剧分集"
                if id > 0 { target = .video("ep\(id)") }
            default: name = "分享"
            }
            body = [owner, info.text("headline"), info.text("source_desc")]
        case 8:
            name = "系统撤回"
            body = extraText.isEmpty ? ["已撤回消息"] : extraText
        case 9:
            name = "小程序"
            heading = heading.isEmpty ? info.text("name") : heading
            pics = [info.text("cover"), info.text("icon")]
            body = extraText
            source = info.text("url")
        case 10:
            name = "消息通知"
            body = [info.text("text")]
            subscription = SocialSubscription(info.object("cosmo"), sender: sender)
            let notifier = info.object("notifier")
            addAction(notifier.text("nickname"), notifier.text("jump_url"))
            for module in info.items("msg_item_modules") {
                let score = module.object("qoe_module")
                addAction(score.text("title"), score.text("url"))
            }
            let biz = info.object("biz_content")
            if !biz.isEmpty {
                name = [1: "视频预约", 2: "直播预约", 3: "赛事预约"][biz.int("biz_type")] ?? "预约提醒"
                pics = [biz.text("cover").isEmpty ? biz.text("backup_cover") : biz.text("cover")]
                if biz.int("biz_type") == 1 { target = SocialLink.archive(biz.int("biz_id1")) }
                if biz.int("biz_type") == 3, biz.int("biz_id2") > 0 { target = .video("live:" + biz.text("biz_id2")) }
                if biz.int("duration") > 0 { body.append(clockText(Double(biz.int("duration")))) }
                let notifier = info.object("notifier")
                if !notifier.text("name").isEmpty { body.append(notifier.text("name")) }
            }
            for suffix in ["", "_2", "_3"] {
                let url = info.text("jump_uri" + suffix)
                if !url.isEmpty {
                    let caption = info.text("jump_text" + suffix)
                    links.append(
                        SocialCardAction(
                            title: caption.isEmpty ? "查看详情" : caption, link: SocialLink(url), source: url))
                }
            }
        case 11, 17:
            name = "视频"
            target = bvid.map(SocialLink.video) ?? SocialLink.archive(info.int("aid"))
            let duration = info.int("times")
            let attachment = info.object("attach_msg")
            let extra = Self.decode(info.text("attach_msg"))
            body = [
                owner, duration > 0 ? clockText(Double(duration)) : "", attachment.text("content"),
                extra?.text("content") ?? info.text("attach_msg"),
            ]
            pics = [info.text("cover")]
            if info["times"] != nil && duration == 0 && type == 11 {
                target = nil
                heading = "内容已失效"
            }
        case 12:
            name = "专栏"
            let rid = info.int("rid")
            if rid > 0 { target = .article(rid) }
            pics = info["image_urls"] as? [String] ?? []
            body = [owner, info.text("summary")]
        case 13:
            name = "图片卡片"
            pics = [info.text("pic_url")]
            source = info.text("jump_url")
        case 14:
            name = info.text("source").isEmpty ? "分享" : info.text("source")
            pics = [info.text("cover")]
            body = [owner, info.text("desc")]
            let room = info.int("sourceID")
            if name == "直播", room > 0 { target = .video("live:\(room)") }
            source = info.text("url")
        case 15:
            name = "文本分享"
            body = extraText
            source = info.text("url")
            if source.isEmpty { target = SocialLink(extraText.joined(separator: " ")) }
        case 16:
            name = "消息合集"
            body = [info.text("reply_content")]
            for sub in info.items("sub_cards") {
                let url = sub.text("jump_url")
                let subTitle = sub.text("field1")
                let details = [sub.text("field2"), sub.text("field3")].filter { !$0.isEmpty }.joined(separator: " · ")
                links.append(
                    SocialCardAction(
                        title: subTitle.isEmpty ? "查看详情" : subTitle, subtitle: details, link: SocialLink(url),
                        cover: Self.image(sub.text("cover_url")) ?? "", source: url))
            }
        case 18:
            name = "提示"
            let raw = info.text("content")
            let parts =
                (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [Object] ?? info.items("content")
            body = parts.isEmpty ? [raw] : parts.map { $0.text("text") }
            for part in parts { addAction(part.text("text"), part.text("jump_url")) }
        case 19:
            name = "智能助手"
            body = extraText + [info.text("answer"), info.text("question")]
        case 50, 51, 53:
            name = type == 53 ? "订阅提醒" : type == 51 ? "消息更新" : "业务消息"
            body = extraText
            if !rich.isEmpty {
                var paragraph = ""
                for node in rich {
                    let word = node.object("word").text("words")
                    let link = node.object("link")
                    let label = link.object("show_text").text("words")
                    paragraph += [word, label, node.text("raw_text")].first { !$0.isEmpty } ?? ""
                    addAction(label, link.text("link"))
                }
                body.append(paragraph)
            }
            let biz = info.object("biz_content")
            if !biz.isEmpty {
                if heading.isEmpty { heading = biz.text("title") }
                body.append(biz.text("text"))
                pics = [biz.text("cover")]
                source = biz.text("jump_url")
            }
        case 101...118, 201...299, 301...306, 400, 401:
            name = Self.systemName(type)
            body = extraText.isEmpty ? [name] : extraText
        default:
            name = "其他消息"
            body = extraText
            if heading.isEmpty && body.isEmpty && info.items("modules").isEmpty { return nil }
        }
        if source.isEmpty { source = info.text("jump_url") }
        if target == nil { target = SocialLink(source) }
        if target != nil || !source.isEmpty || !album.isEmpty {
            links.append(SocialCardAction(title: "查看" + name, link: target, source: source, albumID: album))
        }
        label = name
        title = heading
        detail = body.filter { !$0.isEmpty && $0 != heading }.joined(separator: "\n")
        images = pics.compactMap(Self.image)
        fields = info.items("modules").map { ($0.text("title"), $0.text("detail")) }
        actions = links
        guard !summary.isEmpty || !images.isEmpty || audioURL != nil else { return nil }
    }
    static func systemName(_ type: Int) -> String {
        switch type {
        case 109, 113: return "收到回复"
        case 110, 114: return "提到我"
        case 111, 115: return "收到赞"
        case 118: return "防骚扰提醒"
        case 301: return "加入群聊"
        case 302: return "退出群聊"
        case 303: return "群聊已冻结"
        case 304, 201: return "群聊已解散"
        case 305: return "群聊已创建"
        case 306: return "群聊通知"
        case 400, 401: return "客服提醒"
        default: return "应援团通知"
        }
    }
}

struct SocialMessageCardView: View {
    @ObservedObject var library: Library
    @ObservedObject var model: PeopleModel
    let card: SocialMessageCard
    func follow(_ action: SocialCardAction) {
        if let link = action.link {
            link.open(library)
            return
        }
        if !action.albumID.isEmpty {
            guard let owner = library.account?.mid else { return }
            Task {
                do {
                    let result = try await model.api.request(
                        "/x/polymer/web-dynamic/v1/detail",
                        [
                            "rid": action.albumID, "type": "2", "timezone_offset": "-480",
                            "features": SocialFeed.detailFeatures,
                        ])
                    guard library.account?.mid == owner else { return }
                    let id = result.object("data").object("item").text("id_str")
                    guard !id.isEmpty else { throw ClientError("相簿已失效") }
                    library.show(.dynamicDetail(id))
                } catch { model.error = error.localizedDescription }
            }
            return
        }
        if !action.source.isEmpty {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(action.source, forType: .string)
            library.flash("已复制链接")
        }
    }
    func actionRow(_ action: SocialCardAction) -> some View {
        Button {
            follow(action)
        } label: {
            HStack {
                if !action.cover.isEmpty {
                    Cover(url: action.cover, width: 224).frame(width: 110, height: 61).clipShape(
                        .rect(cornerRadius: 6))
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(action.title).lineLimit(2)
                    if !action.subtitle.isEmpty { Text(action.subtitle).font(.caption).foregroundStyle(.secondary) }
                    if action.link == nil && action.albumID.isEmpty && !action.source.isEmpty {
                        Text("复制链接").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Image(systemName: action.link == nil && action.albumID.isEmpty ? "doc.on.doc" : "chevron.right")
                    .foregroundStyle(.secondary)
            }.contentShape(Rectangle())
        }.hoverButtons(.plain).disabled(action.link == nil && action.albumID.isEmpty && action.source.isEmpty)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(card.label).font(.caption).foregroundStyle(.secondary)
            if !card.title.isEmpty { Text(card.title).font(.headline).textSelection(.enabled) }
            if let voice = card.audioURL { SocialVoiceButton(url: voice) }
            if !card.images.isEmpty {
                ScrollView(.horizontal) {
                    LazyHStack {
                        ForEach(card.images.indices, id: \.self) { i in
                            Button {
                                model.photo = SocialTarget(id: card.images[i], name: "图片")
                            } label: {
                                Cover(url: card.images[i], width: 600).frame(
                                    width: card.images.count > 1 ? 126 : 277, height: card.images.count > 1 ? 95 : 155
                                ).clipShape(.rect(cornerRadius: 8))
                            }.hoverButtons(.plain)
                        }
                    }
                }.background { VerticalScrollRelay() }
            }
            if !card.detail.isEmpty { Text(card.detail).textSelection(.enabled) }
            ForEach(card.fields.indices, id: \.self) { i in
                HStack(alignment: .top) {
                    Text(card.fields[i].0).foregroundStyle(.secondary)
                    Text(card.fields[i].1).textSelection(.enabled)
                }
            }
            if let key = card.subscription { SocialSubscriptionControl(library: library, key: key) }
            ForEach(card.actions.indices, id: \.self) { i in
                Divider()
                actionRow(card.actions[i])
            }
        }.padding(12).frame(maxWidth: 330, alignment: .leading).background(.quaternary, in: .rect(cornerRadius: 12))
    }
}
