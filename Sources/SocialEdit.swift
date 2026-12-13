import Foundation

// A post can have two server representations. The ordinary dynamic detail may
// expose original node IDs or image dimensions that the Opus summary omits.
enum SocialEdit {
    static func author(_ result: Object, id: String, owner: Int) throws -> Post {
        guard owner > 0, UInt64(id) ?? 0 > 0, let post = Post(result), post.id == id, post.mid == owner else {
            throw ClientError("动态编号或所属账号不符，请刷新后再编辑")
        }
        guard result.object("modules").object("module_blocked").isEmpty else {
            throw ClientError("当前账号无法读取完整原文")
        }
        return post
    }

    static func paragraphs(_ expanded: Object?, post: Post) throws -> [Object] {
        guard let expanded else { return [] }
        let item = expanded.object("item")
        let modules = item.items("modules")
        let author = modules.first { $0["module_author"] is Object }?.object("module_author").int("mid") ?? 0
        let rows = modules.first { $0["module_content"] is Object }?.object("module_content").items("paragraphs") ?? []
        guard expanded.object("fallback").text("id").isEmpty, item.text("id_str") == post.id,
            author == 0 || author == post.mid, !rows.isEmpty,
            !modules.contains(where: { !$0.object("module_blocked").isEmpty })
        else {
            throw ClientError("图文作者、编号或内容不完整，不能使用摘要代替正文")
        }
        return rows
    }

    static func vote(_ card: Object) -> Object {
        let legacy = card.object("vote")
        if !legacy.isEmpty { return legacy }
        let current = card.object("eva3_vote")
        return current["info"] is Object ? current.object("info") : current
    }

    static func recover(_ source: Object, full: [Object], alternate: Object? = nil) throws -> Object {
        var output = source
        var modules = source.object("modules")
        var dynamic = modules.object("module_dynamic")
        var major = dynamic.object("major")
        var opus = major.object("opus")
        var additional = dynamic.object("additional")
        let other = alternate?.object("modules").object("module_dynamic") ?? [:]
        let conflict = ClientError("两个详情版本的原文或卡片不一致，无法合并")
        if let alternate {
            let first = try author(source, id: source.text("id_str"), owner: modules.object("module_author").int("mid"))
            let second = try author(alternate, id: first.id, owner: first.mid)
            guard first.isPrivate == second.isPrivate, source.text("type") == alternate.text("type"),
                second.originalID == first.originalID || first.originalID.isEmpty && UInt64(second.originalID) ?? 0 > 0
            else { throw conflict }
            if first.originalID.isEmpty && !second.originalID.isEmpty { output["orig"] = alternate["orig"] }
            let compare = other.object("desc").text("text")
            let previous = dynamic.object("desc").text("text")
            let summary = opus.object("summary").text("text")
            if !compare.isEmpty {
                if !previous.isEmpty && compare != previous { throw conflict }
                let prefix = summary.replacingOccurrences(of: #"(…|\.{3})$"#, with: "", options: .regularExpression)
                if !prefix.isEmpty && !compare.hasPrefix(prefix) { throw conflict }
            }
            let provided = try SocialCardsForEdit.attachment(data: source, opus: nil, alternate: alternate)
            if !provided.isEmpty {
                output["attach_card"] = provided
            }
            let alt = other.object("additional")
            let primaryType = additional.text("type")
            if !alt.isEmpty && alt.text("type") != "ADDITIONAL_TYPE_NONE" {
                if additional.isEmpty || primaryType == "ADDITIONAL_TYPE_NONE" {
                    additional = alt
                } else {
                    guard primaryType.isEmpty || alt.text("type") == primaryType else { throw conflict }
                }
            }
            var topic = dynamic.object("topic")
            let tag = other.object("topic")
            if tag.int("id") > 0 {
                guard
                    topic.isEmpty
                        || topic.text("name") == tag.text("name")
                            && (topic.int("id") == 0 || topic.int("id") == tag.int("id"))
                else { throw conflict }
                if topic.int("id") == 0 { topic = tag }
                dynamic["topic"] = topic
            }
        }
        let cards = full.map { $0.object("link_card").object("card") }
        let altInfo = other.object("additional")
        let desc = dynamic.object("desc")
        let field = desc.text("text").isEmpty && desc.items("rich_text_nodes").isEmpty ? "summary" : "desc"
        var body = field == "summary" ? opus.object("summary") : desc
        let rich = body.items("rich_text_nodes")
        let voteNodes = rich.filter { $0.text("type") == "RICH_TEXT_NODE_TYPE_VOTE" }
        let fullRich = full.flatMap { $0.object("text").items("nodes") }.map { $0.object("rich") }
        let nodeIDs = (voteNodes + fullRich).filter { $0.text("type") == "RICH_TEXT_NODE_TYPE_VOTE" }.map {
            $0.int("rid")
        }
        var voteID = 0
        for (kind, key) in [("vote", "vote_id"), ("reserve", "rid")] {
            var info = additional.object(kind)
            let others = [altInfo.object(kind)] + cards.map { kind == "vote" ? vote($0) : $0.object(kind) }
            if info.isEmpty && !altInfo.object(kind).isEmpty { info = altInfo.object(kind) }
            var ids = ([info] + others).map { $0.int(key) }.filter { $0 > 0 }
            if kind == "vote" { ids += nodeIDs.filter { $0 > 0 } }
            guard Set(ids).count <= 1 else { throw conflict }
            guard let id = ids.first else { continue }
            if kind == "vote" { voteID = id }
            if !info.isEmpty || kind == "reserve" || !others.allSatisfy(\.isEmpty) {
                if info.isEmpty { info = others.first { $0.int(key) == id } ?? [:] }
                info[key] = id
                if info.text("title").isEmpty && info.text("desc").isEmpty {
                    info["title"] = others.first { $0.int(key) == id && !$0.text("title").isEmpty }?.text("title")
                }
                additional[kind] = info
            }
        }
        if voteID > 0 && !voteNodes.isEmpty {
            body["rich_text_nodes"] = rich.map { node -> Object in
                var value = node
                if node.text("type") == "RICH_TEXT_NODE_TYPE_VOTE" { value["rid"] = voteID }
                return value
            }
        }
        if alternate != nil, !other.object("desc").items("rich_text_nodes").isEmpty {
            let extra = other.object("desc")
            let a = body.items("rich_text_nodes")
            let b = extra.items("rich_text_nodes")
            func plain(_ values: [Object]) -> String {
                values.map { $0.text("orig_text").isEmpty ? $0.text("text") : $0.text("orig_text") }.joined()
            }
            if !a.isEmpty && a.count == b.count && plain(a) == plain(b) {
                body["rich_text_nodes"] = try zip(a, b).map { old, fresh -> Object in
                    var node = old
                    guard old.text("type") == fresh.text("type"), plain([old]) == plain([fresh]) else { throw conflict }
                    if fresh.int("rid") > 0 {
                        guard old.int("rid") == 0 || old.int("rid") == fresh.int("rid") else { throw conflict }
                        node["rid"] = fresh["rid"]
                    }
                    return node
                }
            } else if a.isEmpty && body.text("text") == plain(b) {
                body = extra
            }
        }
        if field == "desc" { dynamic["desc"] = body } else if !opus.isEmpty { opus["summary"] = body }
        let fullPics = full.flatMap { $0.object("pic").items("pics") }
        let legacy = other.object("major").object("draw").items("items")
        if source.text("type") == "DYNAMIC_TYPE_DRAW", fullPics.isEmpty, !legacy.isEmpty {
            if opus.isEmpty && major.object("draw").items("items").isEmpty {
                major["draw"] = other.object("major")["draw"]
            } else if !opus.isEmpty && opus.items("pics").isEmpty {
                opus["pics"] = legacy.map { row -> Object in
                    var image = row
                    image["url"] = row["src"]
                    return image
                }
            }
        }
        if !opus.isEmpty {
            let pics = opus.items("pics").map { pic -> Object in
                var updated = pic
                let url = https(pic.text("url"))
                if !url.isEmpty,
                    let row = (fullPics + legacy).first(where: {
                        https($0.text("url").isEmpty ? $0.text("src") : $0.text("url")) == url
                    })
                {
                    for name in ["width", "height", "size", "img_tags"]
                    where updated[name] == nil || updated[name] is NSNull
                        || (["width", "height"].contains(name) && pic.int(name) == 0)
                    {
                        updated[name] = row[name]
                    }
                }
                return updated
            }
            opus["pics"] = pics
            major["opus"] = opus
        }
        dynamic["additional"] = additional
        dynamic["major"] = major
        modules["module_dynamic"] = dynamic
        output["modules"] = modules
        return output
    }
}

enum SocialEditPlan {
    case remote(Post)
    case local(SocialLayoutDraft)
}

extension BiliService {
    func revisionPlan(_ id: String, owner: Int, asCopy: Bool = false) async throws -> SocialEditPlan {
        let original = session
        let source = try await socialDetail(id).object("item")
        let post = try SocialEdit.author(source, id: id, owner: owner)
        let expanded = post.hasOpus ? try await catalogOpus(id) : nil
        guard original === session else { throw CancellationError() }
        try Task.checkCancellation()
        guard
            expanded?.object("item").items("modules").contains(where: { !$0.object("module_blocked").isEmpty }) != true
        else {
            throw ClientError("当前账号不可读取完整图文")
        }
        if let columnID = try DynamicOriginalRoute.columnID(post: post, source: source, expanded: expanded) {
            let column = try await catalogArticle(columnID)
            guard original === session else { throw CancellationError() }
            return .local(
                try SocialLayoutDraft(
                    source: source, post: post, expanded: expanded, paragraphs: [],
                    reason: "专栏保留原始图文排版，动态接口无法写回专栏。", column: column))
        }
        let rows = try SocialEdit.paragraphs(expanded, post: post)
        func local(_ reason: String) throws -> SocialEditPlan {
            .local(
                try SocialLayoutDraft(source: source, post: post, expanded: expanded, paragraphs: rows, reason: reason))
        }
        guard post.editable else { return try local("此类投稿的原始媒体不能通过动态接口覆盖") }
        if asCopy { return try local("正在编辑本地副本") }
        func restored(_ alternate: Object? = nil) throws -> Post {
            let recovered = try SocialEdit.recover(source, full: rows, alternate: alternate)
            var draft = try SocialDraft.restore(recovered, opusData: expanded)
            if let expanded { try draft.mergeOpus(expanded, id: id) }
            guard draft.publishedImages.count <= SocialDraft.imageLimit else { throw ClientError("原图数量超过动态编辑上限") }
            var resolved = post
            resolved.revision = draft
            return resolved
        }
        do {
            let direct = try restored()
            if direct.revision?.fragments.contains(where: { $0.kind == 2 && $0.target.isEmpty && $0.candidates.isEmpty }
            ) == true {
                do {
                    let alternate = try await socialDetail(id, plainStyle: true).object("item")
                    guard original === session else { throw CancellationError() }
                    return .remote(try restored(alternate))
                } catch let warning as ClientError {
                    var manual = direct
                    manual.revision?.recoveryWarning = warning.message + "。请手动确认提及对象。"
                    return .remote(manual)
                }
            }
            return .remote(direct)
        } catch let problem as ClientError {
            // The plain detail can supply missing IDs, but cannot stand in for an incomplete Opus.
            if !rows.isEmpty, SocialLayoutDraft.requiresLayout(rows) { return try local(problem.message) }
            do {
                let alternate = try await socialDetail(id, plainStyle: true).object("item")
                guard original === session else { throw CancellationError() }
                try Task.checkCancellation()
                return .remote(try restored(alternate))
            } catch let issue as ClientError {
                return try local(issue.message)
            }
        }
    }
    func editablePost(_ id: String, owner: Int) async throws -> Post {
        switch try await revisionPlan(id, owner: owner) {
        case .remote(let post): return post
        case .local(let draft): throw ClientError(draft.reason)
        }
    }
}
