import SwiftUI

// Preserve structured tokens by position. Matching a nickname again would confuse repeated
// display names that refer to different accounts. Text nodes stay freely editable.
struct SocialFragment: Identifiable {
    let id = UUID()
    var text: String
    let kind: Int
    var target: String
    var candidates = [String]()
    let label: String
    var value: Object { ["raw_text": text, "type": kind, "biz_id": target] }

    init(node: Object) throws {
        let raw = node.text("orig_text")
        text = raw.isEmpty ? node.text("text") : raw
        let rid = node.text("rid")
        switch node.text("type") {
        case "RICH_TEXT_NODE_TYPE_TEXT":
            kind = 1
            target = ""
            label = ""
        case "RICH_TEXT_NODE_TYPE_EMOJI":
            kind = 9
            target = ""
            label = "表情"
        case "RICH_TEXT_NODE_TYPE_AT":
            kind = 2
            let linked = SocialLink(node.text("jump_url"))
            if (Int(rid) ?? 0) > 0 {
                target = rid
            } else if case .author(let mid) = linked, mid > 0 {
                target = String(mid)
            } else {
                target = ""
            }
            label = "提及"
            if !text.hasPrefix("@") && !text.isEmpty { text = "@" + text }
        case "RICH_TEXT_NODE_TYPE_VOTE":
            kind = 4
            target = rid
            label = "投票"
        case "RICH_TEXT_NODE_TYPE_BV", "RICH_TEXT_NODE_TYPE_TOPIC", "RICH_TEXT_NODE_TYPE_LOTTERY",
            "RICH_TEXT_NODE_TYPE_VIEW_PICTURE", "RICH_TEXT_NODE_TYPE_WEB", "RICH_TEXT_NODE_TYPE_AV",
            "RICH_TEXT_NODE_TYPE_SEARCH":
            // The web publish protocol recognises these via their original text or URL.
            guard !raw.isEmpty else { throw ClientError("原动态的链接缺少原文，无法安全编辑") }
            kind = 1
            target = ""
            label = "链接"
        default: throw ClientError("原动态包含编辑接口无法保留的富文本，未修改内容")
        }
        if kind == 4 && (Int(target) ?? 0) <= 0 { throw ClientError("原动态的提及或投票编号缺失") }
        if !label.isEmpty && text.isEmpty { throw ClientError("原动态缺少富文本内容") }
    }
}

extension SocialDraft {
    static func restore(_ data: Object, opusData: Object? = nil) throws -> SocialDraft {
        let modules = data.object("modules")
        let author = modules.object("module_author")
        let content = modules.object("module_dynamic")
        let major = content.object("major")
        let opus = major.object("opus")
        let attachment = content.object("additional")
        var draft = SocialDraft()
        if data.text("type") == "DYNAMIC_TYPE_FORWARD" {
            let source = data.object("orig").text("id_str")
            guard let id = UInt64(source), id > 0 else { throw ClientError("转发的原动态已失效") }
            draft.sourceID = source
        }
        draft.title = opus.text("title")
        let badge = author.object("icon_badge").text("text")
        guard badge.isEmpty || badge == "仅自己可见" else { throw ClientError("无法确认原动态可见范围，已停止编辑") }
        draft.isPrivate = badge == "仅自己可见"
        let tag = content.object("topic")
        guard tag.isEmpty || tag.int("id") > 0 else { throw ClientError("原话题缺少编号，不能覆盖原文") }
        if tag.int("id") > 0 { draft.topic = SocialTarget(id: tag.text("id"), name: tag.text("name")) }
        let desc = content.object("desc")
        let body = desc.items("rich_text_nodes").isEmpty && desc.text("text").isEmpty ? opus.object("summary") : desc
        let rich = body.items("rich_text_nodes")
        if rich.isEmpty {
            draft.text = body.text("text")
        } else {
            let fragments = try rich.map(SocialFragment.init)
            if fragments.allSatisfy({ $0.label.isEmpty }) {
                draft.text = fragments.map(\.text).joined()
            } else {
                draft.fragments = fragments
            }
        }
        let pics = opus.isEmpty ? major.object("draw").items("items") : opus.items("pics")
        if data.text("type") == "DYNAMIC_TYPE_DRAW", pics.isEmpty {
            let modules = opusData?.object("item").items("modules") ?? []
            let blocks = modules.flatMap { $0.object("module_content").items("paragraphs") }
            guard !opus.isEmpty, blocks.contains(where: { !$0.object("pic").items("pics").isEmpty }) else {
                throw ClientError("图文动态缺少原图，已阻止将原文覆盖为纯文字")
            }
        }
        for image in pics {
            let src = image.text(opus.isEmpty ? "src" : "url")
            guard !src.isEmpty, image.int("width") > 0, image.int("height") > 0 else {
                throw ClientError("原图资料不完整，未修改动态")
            }
            var fields: Object = ["img_src": src, "img_width": image.int("width"), "img_height": image.int("height")]
            if let size = image["size"] { fields["img_size"] = size }
            if let tags = image["img_tags"] { fields["img_tags"] = tags }
            draft.publishedImages.append(fields)
        }
        // Re-use server attachment identities. Never create a second poll or reservation during an edit.
        let rawCard = try SocialCardsForEdit.attachment(data: data, opus: opusData)
        if data.text("type") == "DYNAMIC_TYPE_COMMON_SQUARE" && rawCard.isEmpty {
            throw ClientError("该活动没有提供原卡片的回写标识")
        }
        if !rawCard.isEmpty {
            draft.originalCard = rawCard
            let description = SocialPostAttachment(attachment)
            draft.cardTitle = description?.title ?? rawCard.object("common_card").text("biz_id")
        } else if !attachment.object("reserve").isEmpty {
            let reserve = attachment.object("reserve")
            let rid = reserve.int("rid")
            guard rid > 0 else { throw ClientError("原动态缺少预约编号") }
            draft.originalCard = [
                "common_card": [
                    "type": 14, "biz_id": rid, "reserve_source": reserve.int("reserve_source"),
                    "reserve_lottery": reserve.int("reserve_lottery"),
                ]
            ]
            draft.cardTitle = reserve.text("title")
        } else if attachment.object("vote").isEmpty && !attachment.isEmpty
            && attachment.text("type") != "ADDITIONAL_TYPE_NONE"
        {
            throw ClientError("这条动态有无法通过网页编辑接口保留的附加卡片，已保留原文")
        }
        if !attachment.object("vote").isEmpty {
            let vote = attachment.object("vote")
            let id = vote.text("vote_id")
            guard vote.int("vote_id") > 0 else { throw ClientError("原投票缺少编号") }
            if !draft.fragments.contains(where: { $0.kind == 4 && $0.target == id }) {
                if draft.fragments.contains(where: { $0.kind == 4 }) { throw ClientError("原动态投票和正文编号不一致") }
                let title = vote.text("title").isEmpty ? vote.text("desc") : vote.text("title")
                if !draft.text.isEmpty {
                    draft.fragments.append(
                        try SocialFragment(node: ["type": "RICH_TEXT_NODE_TYPE_TEXT", "orig_text": draft.text]))
                    draft.text = ""
                }
                draft.fragments.append(
                    try SocialFragment(node: ["type": "RICH_TEXT_NODE_TYPE_VOTE", "orig_text": title, "rid": id]))
            }
        }
        return draft
    }

    func revisionSnapshot() throws -> Data {
        var value: Object = [
            "text": text, "title": title, "parts": fragments.map(\.value), "images": publishedImages,
            "source": sourceID ?? "", "private": isPrivate, "topic": topic?.id ?? "",
        ]
        value["card"] = originalCard
        value["topicName"] = topic?.name ?? ""
        value["mode"] = replyMode
        value["mentionChoices"] = fragments.map(\.candidates)
        return try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
    }
}

extension PostModel {
    func openRevision(_ item: Post, library: Library, asCopy: Bool = false) {
        guard item.mid == library.account?.mid, !busy else { return }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                let plan = try await BiliService.shared.revisionPlan(item.id, owner: item.mid, asCopy: asCopy)
                guard item.mid == library.account?.mid else { throw ClientError("登录账号已切换") }
                guard case .remote(let fresh) = plan else {
                    if case .local(let local) = plan { layoutDraft = local }
                    return
                }
                guard fresh.isPrivate == item.isPrivate else { throw ClientError("原动态可见范围有变化，请刷新后再编辑") }
                editor = .init(editing: fresh)
            } catch { self.error = error.localizedDescription }
        }
    }
}
struct RevisionNodes: View {
    @ObservedObject var model: ComposerStore
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if let warning = model.draft.recoveryWarning { Text(warning).foregroundStyle(.orange) }
            if let id = model.draft.sourceID { Label("保留原动态转发 · \(id)", systemImage: "arrowshape.turn.up.right") }
            if model.draft.originalCard != nil {
                Label("保留原附加卡片 " + model.draft.cardTitle, systemImage: "rectangle.on.rectangle")
            }
            if !model.draft.fragments.isEmpty {
                Text("提及、链接和投票按显示顺序发布。").font(.caption).foregroundStyle(.secondary)
                ForEach($model.draft.fragments) { $fragment in
                    if fragment.label.isEmpty {
                        TextField("正文", text: $fragment.text, axis: .vertical).pointerHighlight().lineLimit(1...12)
                    } else {
                        HStack {
                            Text(fragment.label).foregroundStyle(.secondary)
                            Text(fragment.text).textSelection(.enabled)
                            if fragment.kind == 2 {
                                if !fragment.candidates.isEmpty {
                                    Picker("提及对象", selection: $fragment.target) {
                                        Text("请选择 UID").tag("")
                                        ForEach(fragment.candidates, id: \.self) { id in Text("UID " + id).tag(id) }
                                    }.pointerHighlight().labelsHidden().fixedSize()
                                } else if !fragment.target.isEmpty {
                                    Text("UID " + fragment.target).font(.caption).foregroundStyle(.secondary)
                                }
                                if fragment.target.isEmpty {
                                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).help(
                                        "原文提及身份待确认")
                                }
                                Button("重选") {
                                    model.replacingMention = fragment.id
                                    model.mentionPicker = true
                                }
                            } else if !fragment.target.isEmpty {
                                Text(fragment.target).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if fragment.kind != 4 {
                                Button("移除") { model.draft.fragments.removeAll { $0.id == fragment.id } }
                            }
                        }
                    }
                }
                Text("追加内容").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

extension SocialDraft {
    // Dynamic detail may contain only the beginning of a long post. Read the complete
    // Opus paragraphs and reject layouts that the dynamic edit protocol cannot describe.
    mutating func mergeOpus(_ data: Object, id: String) throws {
        let item = data.object("item")
        let modules = item.items("modules")
        let paragraphs =
            modules.first { !$0.object("module_content").isEmpty }?.object("module_content").items("paragraphs") ?? []
        guard data.object("fallback").text("id").isEmpty, item.text("id_str") == id, !paragraphs.isEmpty,
            !modules.contains(where: { !$0.object("module_blocked").isEmpty })
        else {
            throw ClientError("无法取得完整图文，请勿用摘要覆盖原文")
        }
        if let titleModule = modules.first(where: { $0["module_title"] is Object }) {
            let fullTitle = titleModule.object("module_title").text("text")
            if !fullTitle.isEmpty { title = fullTitle }
        }
        var parts = [SocialFragment]()
        var pics = [Object]()
        var textParagraphs = 0
        var sawCard = false
        let unavailable = ClientError("原文含专栏排版，动态编辑接口无法保留其格式，已保留原文")
        guard !SocialLayoutDraft.requiresLayout(paragraphs) else { throw unavailable }
        for block in paragraphs {
            if let text = block["text"] as? Object {
                if textParagraphs > 0 {
                    parts.append(try SocialFragment(node: ["type": "RICH_TEXT_NODE_TYPE_TEXT", "orig_text": "\n"]))
                }
                textParagraphs += 1
                for node in text.items("nodes") {
                    let rich = node.object("rich")
                    let word = node.object("word")
                    if !rich.isEmpty {
                        var node = rich
                        if rich.text("type") == "RICH_TEXT_NODE_TYPE_VOTE", rich.int("rid") == 0,
                            let existing = fragments.first(where: { $0.kind == 4 })
                        {
                            node["rid"] = existing.target
                        }
                        parts.append(try SocialFragment(node: node))
                    } else if let value = word["words"] as? String {
                        parts.append(
                            try SocialFragment(node: ["type": "RICH_TEXT_NODE_TYPE_TEXT", "orig_text": value]))
                    } else {
                        throw unavailable
                    }
                }
            } else if let pic = block["pic"] as? Object {
                guard !sawCard, !pic.items("pics").isEmpty else { throw unavailable }
                for row in pic.items("pics") {
                    let url = row.text("url")
                    guard !url.isEmpty else { throw unavailable }
                    if let old = publishedImages.first(where: { https($0.text("img_src")) == https(url) }) {
                        var pic = old
                        if let tags = row["img_tags"] as? [Object] {
                            if let previous = old["img_tags"] as? [Object], !NSArray(array: previous).isEqual(to: tags)
                            {
                                throw unavailable
                            }
                            pic["img_tags"] = tags
                        }
                        pics.append(pic)
                    } else {
                        guard row.int("width") > 0, row.int("height") > 0 else { throw unavailable }
                        var image: Object = [
                            "img_src": url, "img_width": row.int("width"), "img_height": row.int("height"),
                        ]
                        if let size = row["size"] { image["img_size"] = size }
                        if let tags = row["img_tags"] { image["img_tags"] = tags }
                        pics.append(image)
                    }
                }
            } else if !block.object("link_card").isEmpty {
                guard !sawCard else { throw unavailable }
                try preserveLinkCard(block.object("link_card"))
                sawCard = true
            } else {
                throw unavailable
            }
        }
        if !pics.isEmpty {
            let summary = publishedImages.map { https($0.text("img_src")) }
            guard pics.map({ https($0.text("img_src")) }).starts(with: summary) else { throw unavailable }
            publishedImages = pics
        }
        try mergeBody(parts)
    }
}
